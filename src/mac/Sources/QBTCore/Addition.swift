// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

package struct Addition: Identifiable {
    package let id = UUID()
    package var file: URL?
    package var source = ""
    package var destination: String
    package var start: Bool
    package var name = ""
    package var category = ""
    package var tags = ""
    package var sequential = false
    package var metadata: Metadata?
    package var skipped: Set<Int> = []

    package init(preferences: Preferences, url: URL? = nil) {
        destination = preferences.savePath
        start = !preferences.addStoppedEnabled
        if let url, url.isFileURL { file = url } else { source = url?.absoluteString ?? "" }
    }

    package static func accepts(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isNewline }),
            let url = URLComponents(string: text), let scheme = url.scheme?.lowercased()
        else { return false }
        if scheme == "magnet" {
            return url.queryItems?.contains {
                $0.name.lowercased() == "xt" && ($0.value?.lowercased().hasPrefix("urn:bt") == true)
            } == true
        }
        return ["https", "http"].contains(scheme) && url.host?.isEmpty == false
    }

    package var valid: Bool {
        guard destination.hasPrefix("/") else { return false }
        if file == nil { return Self.accepts(source.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let metadata else { return false }
        return skipped.count < metadata.info.files.count
    }

    package var parameters: [String: String] {
        var options = [
            "savepath": destination, "rename": name, "category": category, "tags": tags,
            "sequentialDownload": String(sequential), "stopped": String(!start),
        ]
        if let metadata {
            // parseMetadata cached the exact descriptor shown in the preview.
            options["urls"] = metadata.hash
            options["filePriorities"] = metadata.info.files.indices.map { skipped.contains($0) ? "0" : "1" }
                .joined(separator: ",")
        } else {
            options["urls"] = source.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return options
    }
}
