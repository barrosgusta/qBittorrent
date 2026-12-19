// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Main data omits unchanged keys. A new row, or a row in a full update,
// must be complete. Never fill in missing data with invented field values.
private func required<T>(_ value: T?) throws -> T {
    guard let value else { throw EngineFailure.invalidReply }
    return value
}

struct TorrentPatch: Decodable {
    let name, state, category, tags, savePath, contentPath, magnetUri, error: String?
    let size, dlspeed, upspeed, uploaded, downloaded, addedOn, eta: Int64?
    let numSeeds, numLeechs, priority: Int?
    let progress, ratio: Double?
    let downloadPath, shareLimitsMode, shareLimitAction: String?
    let ratioLimit: Double?
    let seedingTimeLimit, inactiveSeedingTimeLimit: Int?
    let forceStart, seqDl, fLPiecePrio, hasMetadata: Bool?

    func merging(id: String, _ previous: Torrent?) throws -> Torrent {
        try Torrent(
            hash: id,
            name: required(name ?? previous?.name),
            state: required(state ?? previous?.state),
            category: required(category ?? previous?.category),
            tags: required(tags ?? previous?.tags),
            savePath: required(savePath ?? previous?.savePath),
            contentPath: required(contentPath ?? previous?.contentPath),
            magnetUri: required(magnetUri ?? previous?.magnetUri),
            error: required(error ?? previous?.error),
            size: required(size ?? previous?.size),
            dlspeed: required(dlspeed ?? previous?.dlspeed),
            upspeed: required(upspeed ?? previous?.upspeed),
            uploaded: required(uploaded ?? previous?.uploaded),
            downloaded: required(downloaded ?? previous?.downloaded),
            addedOn: required(addedOn ?? previous?.addedOn),
            eta: required(eta ?? previous?.eta),
            numSeeds: required(numSeeds ?? previous?.numSeeds),
            numLeechs: required(numLeechs ?? previous?.numLeechs),
            priority: required(priority ?? previous?.priority),
            progress: required(progress ?? previous?.progress),
            ratio: required(ratio ?? previous?.ratio),
            forceStart: required(forceStart ?? previous?.forceStart),
            seqDl: required(seqDl ?? previous?.seqDl),
            fLPiecePrio: required(fLPiecePrio ?? previous?.fLPiecePrio),
            hasMetadata: required(hasMetadata ?? previous?.hasMetadata),
            downloadPath: downloadPath ?? previous?.downloadPath,
            ratioLimit: ratioLimit ?? previous?.ratioLimit,
            seedingTimeLimit: seedingTimeLimit ?? previous?.seedingTimeLimit,
            inactiveSeedingTimeLimit: inactiveSeedingTimeLimit ?? previous?.inactiveSeedingTimeLimit,
            shareLimitsMode: shareLimitsMode ?? previous?.shareLimitsMode,
            shareLimitAction: shareLimitAction ?? previous?.shareLimitAction)
    }
}

struct TransferStatsPatch: Decodable {
    let dlInfoSpeed, upInfoSpeed, dlInfoData, upInfoData: Int64?
    let connectionStatus: String?
    let dhtNodes: Int?
    let useAltSpeedLimits: Bool?

    func merging(_ previous: TransferStats?) throws -> TransferStats {
        try TransferStats(
            dlInfoSpeed: required(dlInfoSpeed ?? previous?.dlInfoSpeed),
            upInfoSpeed: required(upInfoSpeed ?? previous?.upInfoSpeed),
            dlInfoData: required(dlInfoData ?? previous?.dlInfoData),
            upInfoData: required(upInfoData ?? previous?.upInfoData),
            connectionStatus: required(connectionStatus ?? previous?.connectionStatus),
            dhtNodes: required(dhtNodes ?? previous?.dhtNodes))
    }
}

struct MainData: Decodable {
    let rid: Int
    let fullUpdate: Bool?
    let torrents: [String: TorrentPatch]?
    let torrentsRemoved, categoriesRemoved: [String]?
    let categories: [String: CategoryUpdate]?
    let serverState: TransferStatsPatch?

    // The dictionary key is the category name even for partial updates.
    struct CategoryUpdate: Decodable { let savePath: String? }
}

package struct LibrarySnapshot: Sendable {
    package let rows: [Torrent]?
    package let categoryPaths: [String: String]
    package var categories: [String] { categoryPaths.keys.sorted() }
    package let stats: TransferStats
    package let alternate: Bool
    package let fullUpdate: Bool
}

struct SyncState {
    private(set) var rid = 0
    private var rows = [String: Torrent]()
    private var categories = [String: String]()
    private var stats: TransferStats?
    private var alternate = false

    mutating func apply(_ update: MainData) throws -> LibrarySnapshot {
        let full = update.fullUpdate == true
        guard update.rid > 0, full || rid > 0 else { throw EngineFailure.invalidReply }
        if full { self = SyncState() }
        var changed = full
        for id in update.torrentsRemoved ?? [] {
            if rows.removeValue(forKey: id) != nil { changed = true }
        }
        for (id, patch) in update.torrents ?? [:] {
            let row = try patch.merging(id: id, rows[id])
            if row != rows[id] {
                rows[id] = row
                changed = true
            }
        }
        for name in update.categoriesRemoved ?? [] { categories.removeValue(forKey: name) }
        for (name, options) in update.categories ?? [:] {
            categories[name] = options.savePath ?? categories[name] ?? ""
        }
        if let patch = update.serverState {
            stats = try patch.merging(stats)
            alternate = patch.useAltSpeedLimits ?? alternate
        }
        guard let stats else { throw EngineFailure.invalidReply }
        rid = update.rid
        return LibrarySnapshot(
            rows: changed ? Array(rows.values) : nil, categoryPaths: categories,
            stats: stats, alternate: alternate, fullUpdate: full)
    }
}

extension Engine {
    // The actor owns the cursor and applies each patch before acknowledging it.
    package func synchronize(reset: Bool = false) throws -> LibrarySnapshot {
        if reset { syncState = SyncState() }
        do {
            return try nextSnapshot()
        } catch EngineFailure.invalidReply where syncState.rid != 0 {
            syncState = SyncState()
            return try nextSnapshot()
        }
    }

    private func nextSnapshot() throws -> LibrarySnapshot {
        let data: MainData = try call("sync/maindata", ["rid": String(syncState.rid)])
        return try syncState.apply(data)
    }
}
