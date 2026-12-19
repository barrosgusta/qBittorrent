// SPDX-License-Identifier: GPL-2.0-or-later
import QBTCore
import SwiftUI

struct FolderField: View {
    @Binding var path: String
    var body: some View {
        HStack {
            TextField("Folder", text: $path)
            Button("Choose…") { if let folder = chooseFolder() { path = folder } }
        }
    }
}

struct EditView: View {
    let library: Library
    let editor: Editor
    @State private var value = ""
    @State private var folder = ""
    @State private var failure: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editor.title).font(.title2.bold())
            if case .categoryFolder(let name) = editor {
                Label(name, systemImage: "folder")
            } else {
                TextField(editor.title, text: $value).onSubmit { if valid && !busy { save() } }
            }
            switch editor {
            case .category, .categoryFolder:
                FolderField(path: $folder)
                Text("For new transfers only. Leave blank to use the default downloads folder.")
                    .font(.caption).foregroundStyle(.secondary)
            default: EmptyView()
            }
            if case .peer = editor {
                Text("Enter an IP address and port, for example 192.0.2.1:6881.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if case .tags = editor {
                Text("Comma-separated tags replace the current tags. Leave blank to clear them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }.disabled(busy)
        }.padding(24).frame(width: 410).onAppear {
            value = editor.value
            if case .categoryFolder(let name) = editor { folder = library.categoryPaths[name] ?? "" }
        }
    }

    var valid: Bool {
        if case .categoryFolder = editor { return true }
        if case .tags = editor { return true }
        if case .feed = editor { return Addition.accepts(value) && !value.lowercased().hasPrefix("magnet:") }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func save() {
        busy = true
        Task {
            defer { busy = false }
            do {
                switch editor {
                case .rename(let row):
                    try await library.engine.send("torrents/rename", ["hash": row.id, "name": value])
                case .tags(let rows):
                    try await library.engine.send(
                        "torrents/setTags", ["hashes": rows.map(\.id).joined(separator: "|"), "tags": value])
                case .category, .categoryFolder:
                    if !folder.isEmpty, let problem = await Destination.inspect(folder).problem {
                        throw EngineFailure.rejected(problem)
                    }
                    if case .categoryFolder(let name) = editor {
                        try await library.engine.send(
                            "torrents/editCategory", ["category": name, "savePath": folder])
                    } else {
                        try await library.engine.send(
                            "torrents/createCategory", ["category": value, "savePath": folder])
                    }
                case .limits: return
                case .tracker(let row):
                    try await library.engine.send("torrents/addTrackers", ["hash": row.id, "urls": value])
                case .peer(let row):
                    let result: [String: PeerResult] = try await library.engine.call(
                        "torrents/addPeers", ["hashes": row.id, "peers": value])
                    guard result[row.id]?.added == 1 else {
                        throw EngineFailure.rejected("Could not add this peer.")
                    }
                case .feed:
                    try await library.engine.send("rss/addFeed", ["path": "", "url": value])
                }
                await library.refresh()
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}

struct RemovalView: View {
    let library: Library
    let rows: [Torrent]
    @State private var deleteFiles = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Remove \(rows.count == 1 ? "Torrent" : "\(rows.count) Torrents")?", systemImage: "trash")
                .font(.title2.bold())
            Text(rows.prefix(3).map(\.name).joined(separator: "\n")).lineLimit(3).truncationMode(.middle)
            Toggle("Also delete downloaded files", isOn: $deleteFiles)
            Text(
                deleteFiles
                    ? "Downloaded files will be deleted. This can’t be undone."
                    : "Downloaded files will stay on disk."
            )
            .foregroundStyle(deleteFiles ? Color.red : Color.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(deleteFiles ? "Remove and Delete Files" : "Remove", role: .destructive) {
                    library.act("delete", on: rows, ["deleteFiles": String(deleteFiles)])
                    dismiss()
                }
            }
        }.padding(24).frame(width: 420)
    }
}
