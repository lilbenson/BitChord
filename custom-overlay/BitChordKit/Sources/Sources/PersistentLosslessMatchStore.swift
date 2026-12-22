import BitChordCore
import Foundation

/// Layer-1 persistent match record mapping a track (`videoId` or normalized metadata key)
/// directly to its verified lossless source track `(matchedSourceID, externalTrackID)`.
///
/// Only *successful* lossless / Dolby Atmos matches are persisted here — failures and misses are
/// never saved permanently so transient network glitches can never block future upgrades.
public struct PersistentLosslessMatch: Codable, Hashable, Sendable {
    public var trackID: String
    public var matchedSourceID: String
    public var sourceDisplayName: String
    public var externalTrackID: String
    public var qualityInfo: String
    public var isDolbyAtmos: Bool
    public var matchedTitle: String
    public var matchedArtist: String
    public var durationSeconds: Int?
    public var updatedAt: Date

    public init(
        trackID: String,
        matchedSourceID: String,
        sourceDisplayName: String,
        externalTrackID: String,
        qualityInfo: String,
        isDolbyAtmos: Bool = false,
        matchedTitle: String,
        matchedArtist: String,
        durationSeconds: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.matchedSourceID = matchedSourceID
        self.sourceDisplayName = sourceDisplayName
        self.externalTrackID = externalTrackID
        self.qualityInfo = qualityInfo
        self.isDolbyAtmos = isDolbyAtmos
        self.matchedTitle = matchedTitle
        self.matchedArtist = matchedArtist
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
    }
}

/// Layer-1 permanent disk cache for verified lossless matches:
/// `Application Support/LosslessMatchCache/matches.json`.
///
/// Survives app restarts and SideStore updates. When a heard song plays again after its signed
/// stream URL expires, ``SourceResolver`` uses `externalTrackID` to call `/stream/<externalTrackID>`
/// directly in 1 step — completely skipping `/search` and fuzzy matching. If the server ever reports
/// HTTP 404 / `.notFound` for that ID, the stale entry is evicted automatically and normal search runs.
public final class PersistentLosslessMatchStore: @unchecked Sendable {
    public static let shared = PersistentLosslessMatchStore()

    public static let directoryName = "LosslessMatchCache"
    public static let fileName = "matches.json"
    public static let maxEntries = 2_000

    private let store: JSONFileStore
    private let lock = NSLock()
    private var byTrackID: [String: PersistentLosslessMatch] = [:]

    public init(store: JSONFileStore = .applicationSupport(PersistentLosslessMatchStore.directoryName, excludedFromBackup: false)) {
        self.store = store
        if let loaded = try? store.load([String: PersistentLosslessMatch].self, from: Self.fileName) {
            self.byTrackID = loaded
        }
    }

    public static var storagePathDescription: String {
        "Application Support/BitChord/\(directoryName)/\(fileName)"
    }

    /// Looks up a previously matched lossless track by YouTube `videoId` first, then by normalized
    /// `title|artist|duration` key (with ±1 s tolerance).
    public func match(for target: TrackMatcher.Target) -> PersistentLosslessMatch? {
        let keys = Self.lookupKeys(for: target)
        guard !keys.isEmpty else { return nil }
        return lock.withLock {
            for key in keys {
                if let hit = byTrackID[key] {
                    return hit
                }
            }
            return nil
        }
    }

    public func match(forVideoId videoId: String) -> PersistentLosslessMatch? {
        guard !videoId.isEmpty else { return nil }
        return lock.withLock { byTrackID[Self.videoKey(videoId)] }
    }

    /// Persists a *successful* lossless match. Never call this for failed or lossy results.
    public func save(_ record: PersistentLosslessMatch, target: TrackMatcher.Target? = nil) {
        guard !record.trackID.isEmpty,
              !record.matchedSourceID.isEmpty,
              !record.externalTrackID.isEmpty else { return }
        let snapshot: [String: PersistentLosslessMatch] = lock.withLock {
            let vKey = Self.videoKey(record.trackID)
            byTrackID[vKey] = record
            if let target {
                let metaKey = Self.metadataKey(title: target.title, artist: target.artist, durationSec: target.durationSec)
                if !metaKey.isEmpty {
                    byTrackID[metaKey] = record
                }
            }
            if byTrackID.count > Self.maxEntries {
                let sorted = byTrackID.sorted { $0.value.updatedAt > $1.value.updatedAt }
                byTrackID = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.maxEntries).map { ($0.key, $0.value) })
            }
            return byTrackID
        }
        persistAsync(snapshot)
    }

    /// Refreshes `updatedAt` (and optionally `qualityInfo`) when a cached match hits successfully.
    public func touch(trackID: String, qualityInfo: String? = nil, isDolbyAtmos: Bool? = nil) {
        guard !trackID.isEmpty else { return }
        let snapshot: [String: PersistentLosslessMatch]? = lock.withLock {
            let vKey = Self.videoKey(trackID)
            guard var record = byTrackID[vKey] else { return nil }
            let now = Date()
            let qualityChanged = qualityInfo.map { !$0.isEmpty && $0 != record.qualityInfo } ?? false
            let atmosChanged = isDolbyAtmos.map { $0 != record.isDolbyAtmos } ?? false
            // Throttle disk writes if touched recently and metadata is unchanged.
            guard qualityChanged || atmosChanged || now.timeIntervalSince(record.updatedAt) > 3_600 else {
                return nil
            }
            if let qualityInfo, !qualityInfo.isEmpty { record.qualityInfo = qualityInfo }
            if let isDolbyAtmos { record.isDolbyAtmos = isDolbyAtmos }
            record.updatedAt = now
            byTrackID[vKey] = record
            return byTrackID
        }
        if let snapshot { persistAsync(snapshot) }
    }

    /// Evicts a stale match when its `externalTrackID` is no longer valid on the source (e.g. HTTP 404).
    public func invalidate(for target: TrackMatcher.Target, sourceConfigId: String? = nil, externalTrackID: String? = nil) {
        let keys = Self.lookupKeys(for: target)
        let snapshot: [String: PersistentLosslessMatch]? = lock.withLock {
            var changed = false
            for key in keys {
                guard let existing = byTrackID[key] else { continue }
                if let sourceConfigId, existing.matchedSourceID != sourceConfigId { continue }
                if let externalTrackID, existing.externalTrackID != externalTrackID { continue }
                byTrackID.removeValue(forKey: key)
                changed = true
            }
            return changed ? byTrackID : nil
        }
        if let snapshot {
            SourcesLog.d("persistent-match: evicted stale match for '\(target.title)'")
            persistAsync(snapshot)
        }
    }

    /// Clears all persisted automatic matches (e.g. when the user switches Explicit / Clean edition preference).
    public func clearAll() {
        let snapshot: [String: PersistentLosslessMatch] = lock.withLock {
            byTrackID.removeAll()
            return byTrackID
        }
        persistAsync(snapshot)
    }

    public var count: Int {
        lock.withLock { byTrackID.count }
    }

    // MARK: - Keying & Persistence

    private static func videoKey(_ videoId: String) -> String {
        "v:\(videoId)"
    }

    private static func metadataKey(title: String, artist: String, durationSec: Int?) -> String {
        let base = LosslessResolutionCache.normalizedKey(title: title, artist: artist, durationSec: durationSec)
        return base.isEmpty ? "" : "m:\(base)"
    }

    private static func lookupKeys(for target: TrackMatcher.Target) -> [String] {
        var keys: [String] = []
        if let videoId = target.videoId?.nonBlank, SourceRegistry.parseTrackKey(videoId) == nil {
            keys.append(videoKey(videoId))
        }
        let exact = metadataKey(title: target.title, artist: target.artist, durationSec: target.durationSec)
        if !exact.isEmpty { keys.append(exact) }
        if let sec = target.durationSec, sec > 0 {
            keys.append(metadataKey(title: target.title, artist: target.artist, durationSec: sec - 1))
            keys.append(metadataKey(title: target.title, artist: target.artist, durationSec: sec + 1))
        }
        return keys
    }

    private func persistAsync(_ snapshot: [String: PersistentLosslessMatch]) {
        let store = self.store
        DispatchQueue.global(qos: .utility).async {
            do {
                try store.save(snapshot, to: Self.fileName)
            } catch {
                SourcesLog.w("persistent-match: failed to persist matches", error: error)
            }
        }
    }
}
