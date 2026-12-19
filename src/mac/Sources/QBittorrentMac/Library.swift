// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import QBTCore
import SwiftUI
import UniformTypeIdentifiers

enum Editor: Identifiable {
    case rename(Torrent)
    case tags([Torrent])
    case category
    case tracker(Torrent)
    case peer(Torrent)
    case feed
    var id: String { title }
    var title: String {
        switch self {
        case .rename: "Rename Torrent"
        case .tags: "Set Tags"
        case .category: "New Category"
        case .tracker: "Add Tracker"
        case .peer: "Add Peer"
        case .feed: "Add RSS Feed"
        }
    }
    var value: String {
        switch self {
        case .rename(let item): item.name
        case .tags(let rows): rows.count == 1 ? rows[0].tags : ""
        default: ""
        }
    }
}

@MainActor @Observable
final class Library {
    let engine = Engine()
    var ready = false
    var starting = false
    var failure: String?
    var errorMessage: String?
    var preferences: Preferences?
    var version = ""
    var torrents: [Torrent] = []
    var stats: TransferStats?
    var alternate = false
    var categories: [String] = []
    var section: SectionChoice? = .transfers(.all)
    var query = ""
    var selection: Set<String> = []
    var addition: Addition?
    var creator = false
    var editor: Editor?
    var removal: [Torrent] = []
    var pending: [URL] = []
    var sortOrder = [KeyPathComparator(\Torrent.addedOn, order: .reverse)]
    private var refreshing = false

    var visible: [Torrent] {
        let scope = section ?? .transfers(.all)
        return torrents.filter { item in
            scope.includes(item)
                && (query.isEmpty
                    || [item.name, item.category, item.tags, item.hash].contains {
                        $0.localizedCaseInsensitiveContains(query)
                    })
        }.sorted(using: sortOrder)
    }
    var selected: [Torrent] { visible.filter { selection.contains($0.id) } }
    var tags: [String] { Set(torrents.flatMap(\.tagNames)).sorted() }

    func connect() async {
        guard !starting && !ready else { return }
        starting = true
        failure = nil
        defer { starting = false }
        do {
            let profile = URL.applicationSupportDirectory.appending(path: "qBittorrent Swift")
            guard let appURL = Bundle.main.executableURL else { throw EngineFailure.stopped }
            var executable = appURL.deletingLastPathComponent().appending(path: "qbt-engine")
            #if DEBUG
                // Xcode can launch the SwiftPM executable directly after packaging the helper once.
                if let enginePath = ProcessInfo.processInfo.environment["QBT_ENGINE_PATH"] {
                    executable = URL(fileURLWithPath: enginePath)
                } else if !FileManager.default.isExecutableFile(atPath: executable.path) {
                    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                        .deletingLastPathComponent().deletingLastPathComponent()
                        .deletingLastPathComponent().deletingLastPathComponent()
                    executable = repo.appending(
                        path: "build/macos/qBittorrent Swift.app/Contents/MacOS/qbt-engine")
                }
            #endif
            try await engine.start(executable: executable, profile: profile)
            version = try await engine.call("app/version")
            preferences = try await engine.call("app/preferences")
            try await reloadMetadata()
            ready = true
            await refresh()
            presentNext()
        } catch {
            failure = error.localizedDescription
            await engine.stop()
        }
    }

    func reloadMetadata() async throws {
        let map: [String: QBTCore.Category] = try await engine.call("torrents/categories")
        categories = map.values.map(\.name).sorted()
    }

    func refresh() async {
        guard ready && !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let rows: [Torrent] = try await engine.call("torrents/info")
            let snapshot: TransferStats = try await engine.call("transfer/info")
            let mode: String = try await engine.call("transfer/speedLimitsMode")
            if torrents != rows {
                torrents = rows
                selection.formIntersection(Set(visible.map(\.id)))
            }
            stats = snapshot
            alternate = mode == "1"
        } catch {
            ready = false
            failure = error.localizedDescription
            await engine.stop()
        }
    }

    func update(_ new: Preferences) async throws {
        guard let preferences else { throw EngineFailure.stopped }
        let json = try new.changes(from: preferences)
        try await engine.send("app/setPreferences", ["json": json])
        self.preferences = try await engine.call("app/preferences")
    }

    func perform(_ route: String, _ params: [String: String] = [:]) {
        Task {
            do {
                try await engine.send(route, params)
                await refresh()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func act(_ action: String, on rows: [Torrent], _ params: [String: String] = [:]) {
        guard !rows.isEmpty else { return }
        var arguments = params
        arguments["hashes"] = rows.map(\.id).joined(separator: "|")
        perform("torrents/" + action, arguments)
    }

    func receive(_ url: URL) {
        guard
            (url.isFileURL && url.pathExtension.lowercased() == "torrent")
                || Addition.accepts(url.absoluteString)
        else {
            errorMessage = "Choose a .torrent file, magnet link or HTTP URL."
            return
        }
        pending.append(url)
        presentNext()
    }

    func presentNext() {
        guard ready, let preferences, addition == nil, !creator, editor == nil, removal.isEmpty,
            !pending.isEmpty
        else { return }
        addition = Addition(preferences: preferences, url: pending.removeFirst())
    }

    func addLink() {
        guard let preferences, addition == nil else { return }
        addition = Addition(preferences: preferences)
    }

    func openFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach { receive($0) } }
    }

    func move(_ rows: [Torrent]) {
        if let path = chooseFolder() { act("setLocation", on: rows, ["location": path]) }
    }
}

@MainActor
func chooseFolder() -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    return panel.runModal() == .OK ? panel.url?.path : nil
}
