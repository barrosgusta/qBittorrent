// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

package struct Addition: Identifiable {
    package let id = UUID()
    package var file: URL?
    package var source = ""
    package var destination: String
    package let temporaryFolder: String?
    package var start: Bool
    package var name = ""
    package var category = ""
    package var tags = ""
    package var sequential = false
    package var metadata: Metadata?
    package var skipped: Set<Int> = []

    package init(preferences: Preferences, url: URL? = nil) {
        destination = preferences.savePath
        temporaryFolder = preferences.tempPathEnabled ? preferences.tempPath : nil
        start = !preferences.addStoppedEnabled
        if let url, url.isFileURL { file = url } else { source = url?.absoluteString ?? "" }
    }

    package mutating func chooseCategory(_ name: String, paths: [String: String], defaultFolder: String) {
        category = name
        let path = paths[name] ?? ""
        if path.isEmpty {
            destination = defaultFolder
        } else if path.hasPrefix("/") {
            destination = path
        } else {
            destination = URL(fileURLWithPath: defaultFolder).appending(path: path).standardizedFileURL.path
        }
    }

    package func checkStorage() async throws {
        for path in [destination, temporaryFolder].compactMap({ $0 }) {
            let check = await Destination.inspect(path)
            if let problem = check.problem {
                throw EngineFailure.rejected("\(problem) (\(path))")
            }
            if let available = check.available, let selectedSize, selectedSize > available {
                throw EngineFailure.rejected("Insufficient free space in \(path).")
            }
        }
    }

    package static func accepts(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isNewline }),
            let url = URLComponents(string: text), let scheme = url.scheme?.lowercased()
        else { return false }
        if scheme == "magnet" {
            return url.queryItems?.contains {
                guard $0.name.lowercased() == "xt", let value = $0.value?.lowercased() else { return false }
                if value.hasPrefix("urn:btih:") {
                    let hash = value.dropFirst("urn:btih:".count)
                    if hash.count == 32 {
                        return hash.allSatisfy { ("a"..."z").contains($0) || ("2"..."7").contains($0) }
                    }
                    return hash.count == 40 && hash.allSatisfy(\.isHexDigit)
                }
                if value.hasPrefix("urn:btmh:1220") {
                    let hash = value.dropFirst("urn:btmh:1220".count)
                    return hash.count == 64 && hash.allSatisfy(\.isHexDigit)
                }
                return false
            } == true
        }
        return ["https", "http"].contains(scheme) && url.host?.isEmpty == false
    }

    package var valid: Bool {
        guard destination.hasPrefix("/") else { return false }
        if file == nil && !Self.accepts(link) { return false }
        guard let metadata else { return file == nil }
        return skipped.count < metadata.info.files.count
    }

    package var link: String { source.trimmingCharacters(in: .whitespacesAndNewlines) }

    package var selectedSize: Int64? {
        guard let metadata else { return nil }
        return skipped.reduce(metadata.info.length) { size, index in
            size - metadata.info.files[index].length
        }
    }

    package func duplicate(in rows: [Torrent]) -> Torrent? {
        if let hash = metadata?.hash, let existing = rows.first(where: { $0.hash == hash }) {
            return existing
        }
        guard link.lowercased().hasPrefix("magnet:") else { return nil }
        func identifiers(_ magnet: String) -> Set<String> {
            let items = URLComponents(string: magnet)?.queryItems ?? []
            return Set(items.compactMap { $0.name.lowercased() == "xt" ? $0.value?.lowercased() : nil })
        }
        let keys = identifiers(link)
        guard !keys.isEmpty else { return nil }
        return rows.first { row in
            let uri = row.magnetUri.lowercased()
            return keys.contains(where: uri.contains) && !keys.isDisjoint(with: identifiers(uri))
        }
    }

    package var parameters: [String: String] {
        var options = [
            "savepath": destination, "rename": name, "category": category, "tags": tags,
            "sequentialDownload": String(sequential), "stopped": String(!start),
        ]
        options["autoTMM"] = "false"
        options["useDownloadPath"] = String(temporaryFolder != nil)
        if let temporaryFolder { options["downloadPath"] = temporaryFolder }
        if let metadata {
            // Keep the original link as the cache key for v1 links to hybrid torrents.
            options["urls"] = file == nil ? link : metadata.hash
            options["filePriorities"] = metadata.info.files.indices.map { skipped.contains($0) ? "0" : "1" }
                .joined(separator: ",")
        } else {
            options["urls"] = link
        }
        return options
    }
}

private struct MetadataResponse: Decodable {
    let hash: String?
    let info: Metadata.Info?
}

extension Engine {
    package func preview(source: String, timeout: Duration = .seconds(60)) async throws -> Metadata {
        guard Addition.accepts(source) else {
            throw EngineFailure.rejected("Enter a magnet link or torrent URL.")
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            while true {
                try Task.checkCancellation()
                let response: MetadataResponse = try call("torrents/fetchMetadata", ["source": source])
                if let hash = response.hash, let info = response.info {
                    return Metadata(hash: hash, info: info)
                }
                guard ContinuousClock.now < deadline else {
                    throw EngineFailure.rejected(
                        "No metadata received. Try again later or add the link without a preview.")
                }
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch {
            cancelPreview(source)
            throw error
        }
    }

    package func cancelPreview(_ source: String) {
        // The controller percent-decodes its cancel parameter once.
        let escaped = source.replacingOccurrences(of: "%", with: "%25")
        try? send("torrents/cancelFetchMetadata", ["source": escaped])
    }
}
