// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing

@testable import QBTCore

private let helper = ProcessInfo.processInfo.environment["QBT_TEST_ENGINE"]

private func makeProfile(_ profile: URL) throws {
    let config = profile.appending(path: "qBittorrent/config")
    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    let ini = #"""
        [BitTorrent]
        Session\DHTEnabled=false
        Session\LSDEnabled=false
        Session\PeXEnabled=false
        Session\Interface=lo0
        Session\InterfaceAddress=127.0.0.1
        [Network]
        PortForwardingEnabled=false
        [Preferences]
        Connection\ResolvePeerCountries=false
        """#
    try ini.write(to: config.appending(path: "qBittorrent.ini"), atomically: true, encoding: .utf8)
}

private func seedFiles(in profile: URL) throws -> (URL, URL) {
    let torrent = profile.appending(path: "Small file.torrent")
    let payload = profile.appending(path: "Sample.txt")
    // Private, trackerless, one-piece torrent containing the five bytes "hello".
    let prefix = "d4:infod6:lengthi5e4:name10:Sample.txt12:piece lengthi16384e6:pieces20:"
    let piece = Data([
        0xaa, 0xf4, 0xc6, 0x1d, 0xdc, 0xc5, 0xe8, 0xa2, 0xda, 0xbe, 0xde, 0x0f, 0x3b, 0x48, 0x2c, 0xd9,
        0xae, 0xa9, 0x43, 0x4d,
    ])
    try (Data(prefix.utf8) + piece + Data("7:privatei1eee".utf8)).write(to: torrent)
    try Data("hello".utf8).write(to: payload)
    return (torrent, payload)
}

private func waitFor(_ engine: Engine, matching predicate: ([Torrent]) -> Bool) async throws -> [Torrent] {
    for _ in 0..<100 {
        let items: [Torrent] = try await engine.call("torrents/info")
        if predicate(items) { return items }
        try await Task.sleep(for: .milliseconds(120))
    }
    throw EngineFailure.timedOut
}

@Suite(.enabled(if: helper != nil, "Set QBT_TEST_ENGINE to the packaged helper"))
struct EngineTests {
    @Test func refusesAnImplicitDesktopProfile() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try #require(helper))
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationReason == .exit)
        #expect(process.terminationStatus == 1)
    }

    // One minute is the shortest positive rule. Keep this seed idle so that
    // the engine cannot rely on peer activity to refresh its elapsed time.
    @Test(.timeLimit(.minutes(2)))
    func idleSeedingStopsAtTimeLimit() async throws {
        let executable = URL(fileURLWithPath: try #require(helper))
        let profile = URL(fileURLWithPath: "/tmp").appending(path: UUID().uuidString)
        try makeProfile(profile)
        defer { try? FileManager.default.removeItem(at: profile) }
        let (torrent, payload) = try seedFiles(in: profile)
        let engine = Engine()
        try await engine.start(executable: executable, profile: profile)
        do {
            let result: AddResult = try await engine.call(
                "torrents/add", ["savepath": profile.path], file: torrent)
            let hash = try #require(result.addedTorrentIds.first)
            _ = try await waitFor(engine) { $0.first?.status == "Seeding" }
            try await engine.send(
                "torrents/setShareLimits",
                [
                    "hashes": hash, "ratioLimit": "-1", "seedingTimeLimit": "1",
                    "inactiveSeedingTimeLimit": "-1", "shareLimitsMode": "MatchAny",
                    "shareLimitAction": "Stop",
                ])
            try await Task.sleep(for: .seconds(15))
            let active: [Torrent] = try await engine.call("torrents/info")
            #expect(active.first?.status == "Seeding")
            try await Task.sleep(for: .seconds(60))
            let stopped = try await waitFor(engine) { $0.first?.state == "stoppedUP" }
            #expect(stopped.first?.id == hash)
            #expect(try Data(contentsOf: payload) == Data("hello".utf8))
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func transfers() async throws {
        let executable = URL(fileURLWithPath: try #require(helper))
        let profile = URL(fileURLWithPath: "/tmp").appending(path: UUID().uuidString)
        try makeProfile(profile)
        defer { try? FileManager.default.removeItem(at: profile) }
        let (torrent, payload) = try seedFiles(in: profile)
        let engine = Engine()
        try await engine.start(executable: executable, profile: profile)
        do {
            let initial = try await engine.synchronize()
            #expect(initial.fullUpdate && initial.rows?.isEmpty == true)
            let second = try await engine.synchronize()
            #expect(!second.fullUpdate && second.rows == nil)
            let preferences: Preferences = try await engine.call("app/preferences")
            #expect(!preferences.dht && !preferences.upnp && !preferences.lsd && !preferences.pex)
            var modified = preferences
            modified.dlLimit = 32768
            let patch = try modified.changes(from: preferences)
            #expect(patch == #"{"dl_limit":32768}"#)
            try await engine.send("app/setPreferences", ["json": patch])
            let applied: Preferences = try await engine.call("app/preferences")
            #expect(applied.dlLimit == 32768)
            let preview: [Metadata] = try await engine.call("torrents/parseMetadata", file: torrent)
            var draft = Addition(preferences: preferences, url: torrent)
            #expect(!draft.valid)
            let metadata: Metadata = try #require(preview.first)
            draft.metadata = metadata
            #expect(draft.metadata?.info.name == "Sample.txt")
            draft.destination = profile.path
            draft.start = false
            draft.skipped = [0]
            #expect(!draft.valid)
            draft.skipped = []
            #expect(draft.valid)
            let added: AddResult = try await engine.call("torrents/add", draft.parameters)
            let hash = try #require(added.addedTorrentIds.first)
            _ = try await waitFor(engine) { $0.first?.id == hash }
            let delta = try await engine.synchronize()
            #expect(!delta.fullUpdate && delta.rows?.first?.hash == hash)
            let hashes = ["hashes": hash]
            let args = ["hash": hash]
            let files: [TorrentFile] = try await engine.call("torrents/files", args)
            #expect(files.first?.size == 5)
            let trackers: [Tracker] = try await engine.call("torrents/trackers", args)
            #expect(trackers.allSatisfy { $0.status == 0 })
            let peers: PeerList = try await engine.call("sync/torrentPeers", args)
            #expect(peers.peers.isEmpty)
            _ = try await engine.call("transfer/info", as: TransferStats.self)
            _ = try await engine.call("log/main", as: [LogEntry].self)
            _ = try await engine.call("rss/items", ["withData": "true"], as: [String: Feed].self)
            try await engine.send("torrents/createCategory", ["category": "Test"])
            try await engine.send("torrents/setCategory", ["hashes": hash, "category": "Test"])
            try await engine.send("torrents/setTags", ["hashes": hash, "tags": "sample,local"])
            try await engine.send("torrents/rename", ["hash": hash, "name": "Café – 测试"])
            try await engine.send("torrents/start", hashes)
            let items = try await waitFor(engine) { $0.first?.status == "Seeding" }
            let item = try #require(items.first)
            let changed = try await engine.synchronize()
            #expect(changed.categories == ["Test"])
            #expect(changed.rows?.first?.name == item.name)
            #expect(changed.rows?.first?.category == "Test")
            let states: [Int] = try await engine.call("torrents/pieceStates", args)
            #expect(states == [2])
            _ = try await engine.call("torrents/pieceAvailability", args, as: [Int].self)
            #expect(item.complete && item.name == "Café – 测试")
            #expect(SectionChoice.category("Test").includes(item))
            #expect(SectionChoice.tag("local").includes(item))
            #expect(StatusFilter.completed.includes(item))
            try await engine.send("torrents/stop", hashes)
            _ = try await waitFor(engine) { $0.first?.stopped == true }
            await engine.stop()
            try await engine.start(executable: executable, profile: profile)
            let restored = try await waitFor(engine) { $0.first?.stopped == true }
            #expect(restored.first?.id == hash)
            #expect(restored.first?.name == item.name)
            let restarted = try await engine.synchronize()
            #expect(restarted.fullUpdate && restarted.rows?.first?.hash == hash)
            try await engine.send("torrents/delete", ["hashes": hash, "deleteFiles": "false"])
            _ = try await waitFor(engine) { $0.isEmpty }
            let removed = try await engine.synchronize()
            #expect(!removed.fullUpdate && removed.rows?.isEmpty == true)
            #expect(try Data(contentsOf: payload) == Data("hello".utf8))
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func rejectedCommandsDoNotBreakTheNextRequest() async throws {
        let executable = URL(fileURLWithPath: try #require(helper))
        let profile = URL(fileURLWithPath: "/tmp").appending(path: UUID().uuidString)
        try makeProfile(profile)
        defer { try? FileManager.default.removeItem(at: profile) }
        let engine = Engine()
        try await engine.start(executable: executable, profile: profile)
        await #expect(throws: EngineFailure.self) { try await engine.send("app/shutdown") }
        await #expect(throws: EngineFailure.self) { try await engine.send("torrents/start") }
        await #expect(throws: EngineFailure.self) {
            try await engine.send("torrents/add", ["urls": String(repeating: "a", count: 1_048_577)])
        }
        let version: String = try await engine.call("app/version")
        #expect(version.hasPrefix("v"))
        await engine.stop()
        await #expect(throws: EngineFailure.self) { try await engine.send("app/version") }
    }
}

extension EngineTests {
    @Test(.timeLimit(.minutes(1)))
    func createAndTransferOverLoopback() async throws {
        let executable = URL(fileURLWithPath: try #require(helper))
        let root = URL(fileURLWithPath: "/tmp").appending(path: UUID().uuidString)
        let source = root.appending(path: "sender")
        let destination = root.appending(path: "receiver")
        try makeProfile(source)
        try makeProfile(destination)
        defer { try? FileManager.default.removeItem(at: root) }
        let seeder = Engine()
        let receiver = Engine()
        let file = source.appending(path: "Sample.bin")
        let torrent = root.appending(path: "Sample.torrent")
        let data = Data((0..<262144).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: file)
        do {
            try await seeder.start(executable: executable, profile: source)
            try await receiver.start(executable: executable, profile: destination)
            let settings: Preferences = try await seeder.call("app/preferences")
            let ticket: CreationTicket = try await seeder.call(
                "creator/addTask",
                [
                    "sourcePath": file.path, "torrentFilePath": torrent.path, "format": "hybrid",
                    "startSeeding": "false", "private": "false",
                ])
            let args = ["taskID": ticket.taskID]
            for _ in 0..<60 {
                let status: [CreationStatus] = try await seeder.call("creator/status", args)
                if status.first?.status == "Finished" { break }
                if let message = status.first?.errorMessage { throw EngineFailure.rejected(message) }
                try await Task.sleep(for: .milliseconds(100))
            }
            try await seeder.send("creator/deleteTask", args)
            #expect(FileManager.default.fileExists(atPath: torrent.path))
            let senderResult: AddResult = try await seeder.call(
                "torrents/add", ["savepath": source.path], file: torrent)
            let hash = try #require(senderResult.addedTorrentIds.first)
            let seeding = try await waitFor(seeder) { $0.first?.status == "Seeding" }
            let link = try #require(seeding.first?.magnetUri)
            let tracker = try LoopbackTracker(seederPort: settings.listenPort)
            defer { tracker.stop() }
            let magnet = try await link + "&tr=" + tracker.announce()
            let metadata = try await receiver.preview(source: magnet, timeout: .seconds(35))
            #expect(metadata.info.files.count == 1)
            #expect(metadata.info.length == data.count)
            let beforeAdd: [Torrent] = try await receiver.call("torrents/info")
            #expect(beforeAdd.isEmpty)
            var incoming: Preferences = try await receiver.call("app/preferences")
            let temporary = root.appending(path: "Incomplete")
            incoming.tempPath = temporary.path
            incoming.tempPathEnabled = true
            var preview = Addition(preferences: incoming)
            preview.source = magnet
            preview.metadata = metadata
            preview.destination = destination.path
            preview.start = true
            #expect(preview.duplicate(in: seeding)?.id == hash)
            let receiverResult: AddResult = try await receiver.call("torrents/add", preview.parameters)
            await receiver.cancelPreview(magnet)
            #expect(receiverResult.addedTorrentIds.first == hash)
            _ = try await waitFor(receiver) { $0.first?.hasMetadata == true }
            let peer: [String: PeerResult] = try await receiver.call(
                "torrents/addPeers",
                [
                    "hashes": hash, "peers": "127.0.0.1:\(settings.listenPort)",
                ])
            #expect(peer[hash]?.added == 1)
            let output = destination.appending(path: "Sample.bin")
            _ = try await waitFor(receiver) {
                $0.first?.complete == true && FileManager.default.fileExists(atPath: output.path)
            }
            #expect(try Data(contentsOf: output) == data)
            #expect(!FileManager.default.fileExists(atPath: temporary.appending(path: "Sample.bin").path))
        } catch {
            await receiver.stop()
            await seeder.stop()
            throw error
        }
        await receiver.stop()
        await seeder.stop()
    }
}
