// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation

package enum EngineFailure: LocalizedError {
    case stopped, timedOut, invalidReply
    case rejected(String)

    package var errorDescription: String? {
        switch self {
        case .stopped: "The transfer engine stopped. Check whether this profile is already open."
        case .timedOut: "The transfer engine took too long to respond."
        case .invalidReply: "The transfer engine returned an unreadable response."
        case .rejected(let reason): reason
        }
    }
}

private struct Request: Encodable {
    let route: String
    let params: [String: String]
    let file: String?
}

private struct Reply<Value: Decodable>: Decodable {
    let result: Value?
    let error: String?
}

// All child state and blocking pipe operations are confined to the serial queue.
// There is only one outstanding request, including during shutdown.
package actor Engine {
    package init() {}
    nonisolated package var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let queue = DispatchSerialQueue(label: "qBittorrent.engine", qos: .userInitiated)
    var syncState = SyncState()
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    package func start(executable: URL, profile: URL) throws {
        guard self.process == nil else { throw EngineFailure.stopped }
        try FileManager.default.createDirectory(
            at: profile, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        syncState = SyncState()
        let child = Process()
        let requests = Pipe()
        let replies = Pipe()
        child.executableURL = executable
        child.arguments = ["--profile=\(profile.path)", "--confirm-legal-notice"]
        child.standardInput = requests
        child.standardOutput = replies
        try child.run()
        self.process = child
        self.input = requests.fileHandleForWriting
        self.output = replies.fileHandleForReading
        _ = fcntl(requests.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    package func call<T: Decodable & Sendable>(
        _ route: String, _ params: [String: String] = [:],
        file: URL? = nil, as: T.Type = T.self
    ) throws -> T {
        let request = Request(route: route, params: params, file: file?.path)
        var data = try JSONEncoder().encode(request)
        guard data.count <= 1_048_576 else {
            throw EngineFailure.rejected("This request is too large. Try fewer items.")
        }
        data.append(10)
        guard let input = self.input, let output = self.output, self.process?.isRunning == true else {
            throw EngineFailure.stopped
        }
        let response: Data
        do {
            try input.write(contentsOf: data)
            response = try self.readResponse(output)
        } catch {
            // Never let a late response become the reply to a subsequent request.
            self.closePipes()
            throw error
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reply = try decoder.decode(Reply<T>.self, from: response)
        if let error = reply.error { throw EngineFailure.rejected(error) }
        guard let result = reply.result else { throw EngineFailure.invalidReply }
        return result
    }

    package func send(_ route: String, _ params: [String: String] = [:]) throws {
        _ = try call(route, params, as: String.self)
    }

    package func stop() {
        closePipes()
        process?.waitUntilExit()
        process = nil
    }

    private func closePipes() {
        try? input?.close()
        try? output?.close()
        input = nil
        output = nil
    }

    private func readResponse(_ handle: FileHandle) throws -> Data {
        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while result.count < 128 * 1024 * 1024 {
            let ready = poll(&fd, 1, 30_000)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { throw EngineFailure.timedOut }
            // Foundation may wait to fill an entire buffer on a still-open pipe.
            let count = Darwin.read(fd.fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw EngineFailure.stopped }
            result.append(chunk, count: count)
            if chunk[count - 1] == 10 { return result }
        }
        throw EngineFailure.invalidReply
    }
}
