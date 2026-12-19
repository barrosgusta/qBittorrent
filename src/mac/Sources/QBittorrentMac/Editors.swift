// SPDX-License-Identifier: GPL-2.0-or-later
import QBTCore
import SwiftUI

struct AddView: View {
    let library: Library
    @State var draft: Addition
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Torrent").font(.title2.bold())
            if let file = draft.file {
                Label(draft.metadata?.info.name ?? file.lastPathComponent, systemImage: "doc")
                    .lineLimit(1).truncationMode(.middle)
                if let info = draft.metadata?.info {
                    Text(
                        "\(info.files.count - draft.skipped.count) of \(info.files.count) files · \(bytes(info.length)) total"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    List(info.files.indices, id: \.self) { index in
                        HStack {
                            Toggle(
                                info.files[index].path,
                                isOn: Binding(
                                    get: { !draft.skipped.contains(index) },
                                    set: { value in
                                        if value {
                                            draft.skipped.remove(index)
                                        } else {
                                            draft.skipped.insert(index)
                                        }
                                    }
                                )
                            ).lineLimit(1).truncationMode(.middle).help(info.files[index].path)
                            Spacer()
                            Text(bytes(info.files[index].length)).foregroundStyle(.secondary)
                        }
                    }.frame(height: 136).listStyle(.bordered)
                } else if failure == nil {
                    ProgressView().controlSize(.small)
                }
            } else {
                TextField("Magnet link or torrent URL", text: $draft.source).textFieldStyle(.roundedBorder)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Save to")
                    FolderField(path: $draft.destination)
                }
                GridRow {
                    Text("Name")
                    TextField("Original name", text: $draft.name)
                }
                GridRow {
                    Text("Category")
                    Picker("Category", selection: $draft.category) {
                        Text("Uncategorized").tag("")
                        ForEach(library.categories, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden()
                }
                GridRow {
                    Text("Tags")
                    TextField("Comma-separated tags", text: $draft.tags)
                }
            }
            Toggle("Start torrent", isOn: $draft.start)
            Toggle("Download sequentially", isOn: $draft.sequential)
            if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("Add") { submit() }.keyboardShortcut(.defaultAction).disabled(busy || !draft.valid)
            }
        }.padding(24).frame(width: 530).interactiveDismissDisabled(busy)
            .onDisappear {
                if let hash = draft.metadata?.hash {
                    Task { try? await library.engine.send("torrents/cancelFetchMetadata", ["source": hash]) }
                }
            }
            .task {
                guard let file = draft.file else { return }
                do {
                    let parsed: [Metadata] = try await library.engine.call(
                        "torrents/parseMetadata", file: file)
                    guard let first = parsed.first else { throw EngineFailure.invalidReply }
                    if Task.isCancelled {
                        try? await library.engine.send("torrents/cancelFetchMetadata", ["source": first.hash])
                        return
                    }
                    draft.metadata = first
                    draft.skipped = Set(
                        first.info.files.indices.filter { first.info.files[$0].priority == 0 })
                } catch { failure = error.localizedDescription }
            }
    }

    func submit() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let result: AddResult = try await library.engine.call("torrents/add", draft.parameters)
                draft.metadata = nil
                library.section = .transfers(.all)
                library.query = ""
                await library.refresh()
                if !result.addedTorrentIds.isEmpty { library.selection = Set(result.addedTorrentIds) }
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}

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
    @State private var failure: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editor.title).font(.title2.bold())
            TextField(editor.title, text: $value).onSubmit { if valid && !busy { save() } }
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
        }.padding(24).frame(width: 410).onAppear { value = editor.value }
    }

    var valid: Bool {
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
                case .category:
                    try await library.engine.send("torrents/createCategory", ["category": value])
                    try await library.reloadMetadata()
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
