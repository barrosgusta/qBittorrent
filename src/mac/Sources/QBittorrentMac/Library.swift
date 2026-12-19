// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import QBTCore
import SwiftUI
import UniformTypeIdentifiers

struct SpeedSample: Identifiable {
    let date: Date
    let download, upload: Int64
    var id: Date { date }
}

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
    private let profile: URL
    private let helper: URL?

    init(
        profile: URL = URL.applicationSupportDirectory.appending(path: "qBittorrent Swift"),
        helper: URL? = nil
    ) {
        self.profile = profile
        self.helper = helper
    }

    var ready = false
    var starting = false
    var failure: String?
    var errorMessage: String?
    var preferences: Preferences?
    var version = ""
    var torrents: [Torrent] = [] {
        didSet {
            tags = Set(torrents.flatMap(\.tagNames)).sorted()
            rebuildVisible()
        }
    }
    private(set) var tags: [String] = []
    private(set) var visible: [Torrent] = []
    private(set) var history: [SpeedSample] = []
    private(set) var reconnectAttempts = 0
    private(set) var shuttingDown = false
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var needsRefresh = false
    @ObservationIgnored private var needsReset = false
    @ObservationIgnored private var nextRetry = Date.distantPast
    var pendingSelection: String?
    var notice: String?
    var showSpeeds = false
    var stats: TransferStats?
    var alternate = false
    var categories: [String] = []
    var section: SectionChoice? = .transfers(.all) { didSet { rebuildVisible() } }
    var query = "" { didSet { rebuildVisible() } }
    var selection: Set<String> = []
    var addition: Addition?
    var creator = false
    var editor: Editor?
    var removal: [Torrent] = []
    var pending: [URL] = []
    var sortOrder = [KeyPathComparator(\Torrent.addedOn, order: .reverse)] { didSet { rebuildVisible() } }
    private var refreshing = false

    private func rebuildVisible() {
        let scope = section ?? .transfers(.all)
        visible = torrents.filter { item in
            scope.includes(item)
                && (query.isEmpty
                    || [item.name, item.category, item.tags, item.hash].contains {
                        $0.localizedCaseInsensitiveContains(query)
                    })
        }.sorted(using: sortOrder)
    }
    var selected: [Torrent] { selection.isEmpty ? [] : visible.filter { selection.contains($0.id) } }

    func startMonitoring() {
        guard monitor == nil, !shuttingDown else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.shuttingDown else { return }
                if self.ready {
                    await self.refresh()
                } else if self.reconnectAttempts <= 3 && Date.now >= self.nextRetry {
                    await self.connect()
                }
                let seconds = self.ready && !NSApp.isActive ? 5 : 1
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
        }
    }

    func shutdown() async {
        shuttingDown = true
        monitor?.cancel()
        monitor = nil
        ready = false
        await engine.stop()
    }

    private func disconnected(_ error: Error) async {
        guard !shuttingDown else { return }
        ready = false
        failure = error.localizedDescription
        reconnectAttempts += 1
        nextRetry = Date.now.addingTimeInterval([1, 2, 4][min(reconnectAttempts - 1, 2)])
        await engine.stop()
    }

    func retry() async {
        reconnectAttempts = 0
        await connect()
    }

    func resume() async {
        guard !shuttingDown, monitor != nil else { return }
        if ready { await refresh(reset: true) } else { await retry() }
    }

    func connect() async {
        guard !starting && !ready && !shuttingDown && !refreshing else { return }
        starting = true
        failure = nil
        defer { starting = false }
        do {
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
            try await engine.start(executable: helper ?? executable, profile: profile)
            version = try await engine.call("app/version")
            preferences = try await engine.call("app/preferences")
            let snapshot = try await engine.synchronize()
            guard !shuttingDown else { return }
            apply(snapshot)
            reconnectAttempts = 0
            ready = true
            presentNext()
        } catch {
            await disconnected(error)
        }
    }

    private func apply(_ snapshot: LibrarySnapshot) {
        if let rows = snapshot.rows {
            torrents = rows
            selection.formIntersection(Set(visible.map(\.id)))
            if let pendingSelection, rows.contains(where: { $0.id == pendingSelection }) {
                selection = [pendingSelection]
                self.pendingSelection = nil
            }
        }
        if categories != snapshot.categories { categories = snapshot.categories }
        if stats != snapshot.stats { stats = snapshot.stats }
        if alternate != snapshot.alternate { alternate = snapshot.alternate }
        recordSpeed(snapshot.stats)
    }

    func recordSpeed(_ stats: TransferStats, at now: Date = .now) {
        if let last = history.last, now < last.date { history.removeAll() }
        if let last = history.last, now.timeIntervalSince(last.date) < 0.75 { history.removeLast() }
        history.removeAll { now.timeIntervalSince($0.date) > 300 }
        history.append(SpeedSample(date: now, download: stats.dlInfoSpeed, upload: stats.upInfoSpeed))
    }

    func refresh(reset: Bool = false) async {
        guard ready && !shuttingDown else { return }
        needsReset = needsReset || reset
        if refreshing {
            needsRefresh = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        do {
            repeat {
                needsRefresh = false
                let reset = needsReset
                needsReset = false
                let snapshot = try await engine.synchronize(reset: reset)
                guard !shuttingDown else { return }
                apply(snapshot)
            } while needsRefresh
        } catch {
            await disconnected(error)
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
