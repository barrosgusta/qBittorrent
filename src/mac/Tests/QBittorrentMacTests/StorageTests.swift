// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import QBTCore
import SwiftUI
import Testing

@testable import QBittorrentMac

private let testHelper = ProcessInfo.processInfo.environment["QBT_TEST_ENGINE"]

private func sample(_ id: String, _ path: String, state: String = "downloading", temporary: String = "")
    throws -> Torrent
{
    let data: [String: Any] = [
        "name": "Example", "hash": id, "state": state, "category": "", "tags": "", "error": "",
        "magnetUri": "", "priority": 0, "progress": 0.25, "savePath": path, "downloadPath": temporary,
        "contentPath": "", "size": 200, "dlspeed": 0, "upspeed": 0, "ratio": 0,
        "uploaded": 0, "downloaded": 50, "addedOn": 4, "eta": 0, "numSeeds": 1, "numLeechs": 1,
        "hasMetadata": true, "forceStart": false, "seqDl": false, "fLPiecePrio": false,
    ]
    return try JSONDecoder().decode(Torrent.self, from: JSONSerialization.data(withJSONObject: data))
}

@Test func resumesOnlyMatchingDrives() throws {
    let disk = "/Volumes/Media"
    let cache = "/Volumes/Cache"
    let rows = try [
        sample("active", disk + "/Work"), sample("stopped", disk, state: "stoppedDL"),
        sample("unrelated", disk + " Two/Work"), sample("temporary", "/tmp", temporary: disk),
        sample("both", disk, temporary: cache), sample("failed", disk, state: "error"),
    ]
    let mounted = [disk: "original", cache: "cache"]
    var guardState = VolumeRecovery()
    #expect(guardState.disconnect(disk, previous: mounted, rows: rows) == ["active", "temporary", "both"])
    #expect(guardState.disconnect(disk, previous: mounted, rows: rows).isEmpty)
    guardState = try JSONDecoder().decode(VolumeRecovery.self, from: JSONEncoder().encode(guardState))
    #expect(guardState.resumable(rows: rows, mounted: [disk: "replacement"]).isEmpty)
    #expect(guardState.resumable(rows: rows, mounted: [disk: "original"]) == ["active", "temporary"])
    guardState.forget(["active"])
    #expect(guardState.resumable(rows: rows, mounted: mounted) == ["temporary", "both"])
    let moved = try sample("temporary", "/tmp")
    #expect(guardState.resumable(rows: [moved], mounted: mounted).isEmpty)
}

@Test func seedingLimitsStopWithoutRemoving() {
    var limits = SeedingLimits()
    #expect(limits.parameters["ratioLimit"] == "-2")
    limits.mode = .unlimited
    #expect(limits.parameters["ratioLimit"] == "-1")
    limits.mode = .custom
    limits.ratio = .nan
    #expect(!limits.valid)
    limits.useRatio = false
    #expect(!limits.valid)
    limits.useMinutes = true
    limits.minutes = 35
    #expect(limits.valid && limits.parameters["seedingTimeLimit"] == "35")
    #expect(limits.parameters["shareLimitAction"] == "Stop")
    #expect(limits.parameters["shareLimitsMode"] == "MatchAny")
}

@Test @MainActor func watchFolderKeepsFilesAndSkipsLinks() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let input = dir.appending(path: "film.TORRENT")
    try Data([1, 2]).write(to: input)
    try fm.createSymbolicLink(at: dir.appending(path: "link.torrent"), withDestinationURL: input)
    try Data([3]).write(to: dir.appending(path: "other.txt"))
    let folder = WatchFolder(path: dir.path, category: "Video", start: false, volumeID: nil)
    let later = Date.now.addingTimeInterval(30)
    let items = try await folder.scan(now: later)
    #expect(items.map(\.id) == ["film.TORRENT"])
    let storage = Storage(profile: dir)
    storage.add(folder)
    storage.record(try #require(items.first), in: folder)
    let restored = Storage(profile: dir)
    let saved = try #require(restored.folders.first)
    #expect(try await saved.scan(now: later).isEmpty)
    #expect(try Data(contentsOf: input) == Data([1, 2]))
    try Data([1, 2, 3]).write(to: input)
    #expect(try await saved.scan(now: later).count == 1)
    restored.remove(saved)
    #expect(Storage(profile: dir).folders.isEmpty)
    #expect(fm.fileExists(atPath: input.path))
}

@Test(.enabled(if: testHelper != nil, "Set QBT_TEST_ENGINE to the packaged helper"))
@MainActor func watchAndBatchImport() async throws {
    _ = NSApplication.shared
    let root = URL(fileURLWithPath: "/tmp").appending(path: UUID().uuidString)
    let config = root.appending(path: "qBittorrent/config")
    let fm = FileManager.default
    try fm.createDirectory(at: config, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let ini = #"""
        [BitTorrent]
        Session\DHTEnabled=false
        Session\LSDEnabled=false
        Session\PeXEnabled=false
        Session\Interface=lo0
        Session\InterfaceAddress=127.0.0.1
        [Network]
        PortForwardingEnabled=false
        """#
    try ini.write(to: config.appending(path: "qBittorrent.ini"), atomically: true, encoding: .utf8)
    let library = Library(profile: root, helper: URL(fileURLWithPath: try #require(testHelper)))
    await library.connect()
    do {
        var settings = try #require(library.preferences)
        let final = root.appending(path: "Completed").path
        settings.savePath = root.path
        settings.tempPath = root.appending(path: "Incoming").path
        settings.tempPathEnabled = true
        try await library.update(settings)
        #expect(library.preferences?.tempPathEnabled == true)
        #expect(library.preferences?.tempPath == settings.tempPath)
        try await library.engine.send(
            "torrents/createCategory", ["category": "Books", "savePath": root.path])
        await library.refresh()
        try await library.engine.send("torrents/editCategory", ["category": "Books", "savePath": final])
        await library.refresh()
        #expect(library.categoryPaths["Books"] == final)
        let input = root.appending(path: "Demo.torrent")
        let other = root.appending(path: "Second.torrent")
        for (index, url) in [input, other].enumerated() {
            let torrent =
                "d4:infod6:lengthi5e4:name9:Demo\(index).txt12:piece lengthi16384e6:pieces20:012345678901234567897:privatei1eee"
            try Data(torrent.utf8).write(to: url)
            try fm.setAttributes(
                [.modificationDate: Date.now.addingTimeInterval(-60)], ofItemAtPath: url.path)
        }
        library.receive([input, other])
        #expect(library.batch?.urls == [input, other])
        #expect(library.addition == nil && library.torrents.isEmpty)
        library.batch = nil
        let added = try await library.importFile(input, category: "Books", start: false)
        #expect(added)
        for _ in 0..<40 where library.torrents.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            await library.refresh()
        }
        let first = try #require(library.torrents.first)
        #expect(first.savePath == final && first.category == "Books")
        #expect(first.downloadPath == settings.tempPath)
        #expect(try await library.importFile(input, category: "", start: true) == false)
        let rule = WatchFolder(path: root.path, category: "Books", start: false, volumeID: nil)
        library.storage.add(rule)
        await library.scanFolders()
        #expect(library.storage.issues.isEmpty)
        #expect(library.storage.folders.first?.processed.count == 2)
        var limits = SeedingLimits()
        limits.mode = .custom
        limits.ratio = 1.25
        limits.useMinutes = true
        limits.minutes = 32
        var args = limits.parameters
        args["hashes"] = first.id
        try await library.engine.send("torrents/setShareLimits", args)
        for _ in 0..<50 {
            await library.refresh()
            if library.torrents.count == 2 && library.torrents.allSatisfy(\.stopped)
                && library.torrents.first(where: { $0.id == first.id })?.ratioLimit == 1.25
            {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let saved = try #require(library.torrents.first(where: { $0.id == first.id }))
        #expect(saved.ratioLimit == 1.25 && saved.seedingTimeLimit == 32)
        #expect(saved.shareLimitAction == "Stop" && saved.shareLimitsMode == "MatchAny")
        #expect(library.torrents.count == 2 && library.torrents.allSatisfy(\.stopped))
        #expect(fm.fileExists(atPath: input.path) && fm.fileExists(atPath: other.path))
        await library.scanFolders()
        #expect(library.torrents.count == 2)
    } catch {
        await library.shutdown()
        throw error
    }
    await library.shutdown()
}
