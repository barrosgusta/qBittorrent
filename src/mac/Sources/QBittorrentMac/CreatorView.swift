// SPDX-License-Identifier: GPL-2.0-or-later

import QBTCore
import SwiftUI
import UniformTypeIdentifiers

struct CreatorView: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var source: URL?
    @State private var format = "hybrid"
    @State private var isPrivate = false
    @State private var trackers = ""
    @State private var comment = ""
    @State private var progress: Int?
    @State private var failure: String?
    @State private var creation: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create Torrent").font(.title2.bold())
            Group {
                HStack {
                    Label(source?.lastPathComponent ?? "Choose a file or folder", systemImage: "doc")
                        .truncationMode(.middle).lineLimit(1)
                    Spacer()
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        if panel.runModal() == .OK { source = panel.url }
                    }
                }
                Picker("Format", selection: $format) {
                    Text("Hybrid").tag("hybrid")
                    Text("v1").tag("v1")
                    Text("v2").tag("v2")
                }.pickerStyle(.segmented)
                TextField("Trackers, one per line", text: $trackers, axis: .vertical).lineLimit(3...6)
                TextField("Comment", text: $comment)
                Toggle("Private torrent", isOn: $isPrivate)
                Text(
                    "The torrent file contains the names of the source files. Creating it does not start seeding."
                )
                .foregroundStyle(.secondary).font(.callout)
            }.disabled(creation != nil)
            if let progress { ProgressView(value: Double(progress), total: 100) }
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") {
                    creation?.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button("Create…") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(source == nil || creation != nil)
            }
        }.padding(24).frame(width: 490).interactiveDismissDisabled(creation != nil)
    }

    private func save() {
        guard let source else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        panel.nameFieldStringValue = source.lastPathComponent + ".torrent"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        let path = output.resolvingSymlinksInPath().standardizedFileURL.path
        let input = source.resolvingSymlinksInPath().standardizedFileURL.path
        guard path != input, !path.hasPrefix(input + "/"), output.pathExtension.lowercased() == "torrent"
        else {
            failure = "Save the .torrent outside the selected source."
            return
        }
        let encodedTrackers = trackers.split(whereSeparator: \.isNewline).map {
            $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        }.joined(separator: "|")
        let params = [
            "sourcePath": source.path, "torrentFilePath": output.path, "startSeeding": "false",
            "format": format, "private": String(isPrivate), "trackers": encodedTrackers, "comment": comment,
        ]
        progress = 0
        failure = nil
        creation = Task {
            defer {
                progress = nil
                creation = nil
            }
            do {
                let ticket: CreationTicket = try await library.engine.call("creator/addTask", params)
                let args = ["taskID": ticket.taskID]
                defer { Task { try? await library.engine.send("creator/deleteTask", args) } }
                while !Task.isCancelled {
                    let replies: [CreationStatus] = try await library.engine.call("creator/status", args)
                    guard let status = replies.first else { throw EngineFailure.invalidReply }
                    switch status.status {
                    case "Finished":
                        NSWorkspace.shared.activateFileViewerSelecting([output])
                        dismiss()
                        return
                    case "Failed":
                        throw EngineFailure.rejected(status.errorMessage ?? "Could not create the torrent.")
                    default: progress = status.progress ?? 0
                    }
                    try await Task.sleep(for: .milliseconds(350))
                }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
