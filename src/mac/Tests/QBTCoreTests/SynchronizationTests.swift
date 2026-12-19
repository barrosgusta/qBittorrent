// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing

@testable import QBTCore

private func update(_ json: [String: Any]) throws -> MainData {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(MainData.self, from: JSONSerialization.data(withJSONObject: json))
}

@Test func largeLibraryAppliesOnlyReportedChanges() throws {
    let stats: [String: Any] = [
        "dl_info_speed": 200, "up_info_speed": 0, "dl_info_data": 800, "up_info_data": 0,
        "connection_status": "connected", "dht_nodes": 2, "use_alt_speed_limits": false,
    ]
    let row: [String: Any] = [
        "name": "Sample", "state": "downloading", "category": "Media", "tags": "example",
        "save_path": "/tmp", "content_path": "", "error": "", "magnet_uri": "",
        "size": 10000, "dlspeed": 200, "upspeed": 0, "uploaded": 0, "downloaded": 800,
        "added_on": 100, "eta": 47, "num_seeds": 2, "num_leechs": 0, "priority": 1,
        "progress": 0.08, "ratio": 0.0, "force_start": false, "seq_dl": false,
        "f_l_piece_prio": true, "has_metadata": true,
    ]
    var cache = SyncState()
    let rows = Dictionary(uniqueKeysWithValues: (0..<2000).map { (String($0), row) })
    let full = try cache.apply(
        update([
            "full_update": true, "rid": 1, "torrents": rows, "server_state": stats,
            "categories": ["Media": ["name": "Media"]],
        ]))
    #expect(full.rows?.count == 2000)
    let idle = try cache.apply(update(["rid": 2]))
    #expect(idle.rows == nil)
    let partial = try cache.apply(
        update([
            "rid": 3, "torrents": ["22": ["name": "Renamed", "progress": 0.3]],
            "torrents_removed": ["25"], "server_state": ["use_alt_speed_limits": true],
            "categories_removed": ["Media"], "categories": ["My_Archives": ["name": "My_Archives"]],
        ]))
    #expect(partial.rows?.count == 1999)
    let edited = try #require(partial.rows?.first { $0.id == "22" })
    #expect(edited.name == "Renamed" && edited.progress == 0.3)
    #expect(edited.fLPiecePrio && edited.tags == "example" && edited.size == 10000)
    #expect(partial.stats.dlInfoSpeed == 200 && partial.alternate)
    #expect(partial.categories == ["My_Archives"])
    #expect(throws: EngineFailure.self) {
        try cache.apply(update(["rid": 4, "torrents": ["missing": ["name": "Incomplete"]]]))
    }
    #expect(cache.rid == 3)
    let reset = try cache.apply(update(["rid": 5, "full_update": true, "server_state": stats]))
    #expect(reset.rows?.isEmpty == true && reset.categories.isEmpty && !reset.alternate)
}

@Test func previewFoldersRetainOriginalFileIndices() {
    let files = [
        Metadata.File(path: "Books/Notes/B.txt", length: 4, priority: nil),
        Metadata.File(path: "Cover.png", length: 20, priority: nil),
        Metadata.File(path: "Books/Notes/A.txt", length: 6, priority: nil),
        Metadata.File(path: "Books/Index.txt", length: 9, priority: nil),
    ]
    let nodes = PreviewNode.tree(files)
    #expect(nodes.count == 2)
    #expect(nodes[0].name == "Books" && nodes[0].size == 19)
    #expect(nodes[0].indices == IndexSet([0, 2, 3]))
    #expect(nodes[0].children?.first?.indices == IndexSet([0, 2]))
    #expect(nodes[0].children?.first?.children?.first?.id == 2)
}

@Test func destinationChecksDoNotCreateFolders() async throws {
    let parent = FileManager.default.temporaryDirectory
    let proposed = parent.appending(path: UUID().uuidString)
    let directory = await Destination.inspect(proposed.path)
    #expect(directory.problem == nil && directory.available != nil)
    #expect(!FileManager.default.fileExists(atPath: proposed.path))
    let drive = await Destination.inspect("/Volumes/\(UUID().uuidString)/Downloads")
    #expect(drive.problem != nil)
    let relative = await Destination.inspect("Downloads")
    #expect(relative.problem != nil)
}
