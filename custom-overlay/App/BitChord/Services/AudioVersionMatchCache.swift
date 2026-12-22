import BitChordCore
import Foundation
import InnerTube
import Observation

/// Isolated per-track observable state read ONLY by that single row's thumbnail view, so
/// progressive background MV -> Official Album resolution updates only the 1 resolved row with
/// zero whole-playlist SwiftUI redraws.
@MainActor
@Observable
final class TrackAudioMatchSlot {
    var resolvedSong: Song?

    init(resolvedSong: Song? = nil) {
        self.resolvedSong = resolvedSong
    }
}

/// Independent, self-maintaining persistent cache + visible-first low-concurrency resolver for
/// `preferMusicOnly` (MV -> Official Album track matching).
///
/// Completely separate from all frozen lossless upgrade/cache modules (`PersistentLosslessMatchStore`,
/// `LosslessAudioFileCache`, `LosslessResolutionCache`, `ManualLosslessMappingStore`).
///
/// Storage & Auto-Maintenance:
/// - File: `Library/Caches/BitChord/AudioVersionMatchCache/matches.json`
/// - Schema + App Version invalidation: automatically wipes stale entries whenever `schemaVersion`
///   or the app's `CFBundleShortVersionString (CFBundleVersion)` changes on launch.
/// - Dual TTL: `.matchedAlbum` = 14 days, `.noAlbumFound` = 3 days (allows newly published albums
///   to be picked up automatically).
/// - LRU capacity cap: 1,500 entries maximum.
/// - Bounded visible-first progressive queue: max 3 concurrent lookups to prevent rate limiting.
@MainActor
final class AudioVersionMatchCache {
    static let shared = AudioVersionMatchCache()

    /// Bump whenever official-audio matching rules change to force clean re-verification.
    nonisolated static let schemaVersion: Int = 1
    nonisolated static let matchedTTL: TimeInterval = 14 * 24 * 60 * 60
    nonisolated static let notFoundTTL: TimeInterval = 3 * 24 * 60 * 60
    nonisolated static let maxEntries: Int = 1_500
    nonisolated static let maxConcurrentLookups: Int = 3

    enum Outcome: String, Codable, Sendable {
        case matchedAlbum
        case noAlbumFound
    }

    struct Entry: Codable, Sendable {
        let sourceVideoId: String
        let outcome: Outcome
        let matchedSong: Song?
        let cachedAt: Date
        var lastAccessedAt: Date
    }

    private struct StoreEnvelope: Codable, Sendable {
        let schemaVersion: Int
        let appVersion: String
        let entries: [String: Entry]
    }

    private static let diskQueue = DispatchQueue(label: "com.music.bitchord.audioversion.disk", qos: .utility)

    private var entries: [String: Entry] = [:]
    private var slots: [String: TrackAudioMatchSlot] = [:]
    private var slotOrder: [String] = []
    private static let maxSlots = 2_000

    /// Single-flight in-flight lookups keyed by source MV `videoId`.
    private var inFlight: [String: Task<Song?, Never>] = [:]
    /// Visible-first pending queue (LIFO-prioritized so items currently on screen resolve first).
    private var pendingQueue: [(song: Song, repository: YTMusicRepository)] = []
    private var activeWorkerCount: Int = 0
    private var restoreTask: Task<Void, Never>?
    private var persistWorkItem: DispatchWorkItem?
    private var lastPruneAt: Date = .distantPast
    private static let pruneThrottle: TimeInterval = 10 * 60

    nonisolated static var currentAppVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    nonisolated static var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BitChord", isDirectory: true)
            .appendingPathComponent("AudioVersionMatchCache", isDirectory: true)
            .appendingPathComponent("matches.json")
    }

    private init() {
        restoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.restoreFromDisk()
            self.restoreTask = nil
        }
    }

    // MARK: - Isolated Per-Row Observation

    /// Returns the isolated observable slot for `videoId`, pre-seeded synchronously when a valid
    /// `.matchedAlbum` entry is already in memory.
    func slot(for videoId: String) -> TrackAudioMatchSlot {
        if let existing = slots[videoId] {
            return existing
        }
        let initial = matchedSong(for: videoId)
        let created = TrackAudioMatchSlot(resolvedSong: initial)
        slots[videoId] = created
        slotOrder.append(videoId)
        if slots.count > Self.maxSlots {
            pruneOldestSlots()
        }
        return created
    }

    /// Synchronous O(1) lookup for a valid cached official album match (respecting 14-day TTL).
    func matchedSong(for videoId: String) -> Song? {
        guard var entry = entries[videoId] else { return nil }
        let now = Date()
        if isExpired(entry, now: now) {
            entries.removeValue(forKey: videoId)
            slots[videoId]?.resolvedSong = nil
            schedulePersist()
            return nil
        }
        entry.lastAccessedAt = now
        entries[videoId] = entry
        guard entry.outcome == .matchedAlbum, let matched = entry.matchedSong,
              !matched.isVideo, matched.videoId != videoId else {
            return nil
        }
        return matched
    }

    /// True when `videoId` already has an unexpired decision (either `.matchedAlbum` or `.noAlbumFound`).
    func hasFreshDecision(for videoId: String) -> Bool {
        guard let entry = entries[videoId] else { return false }
        return !isExpired(entry, now: Date())
    }

    // MARK: - Visible-First Progressive Resolution

    /// Enqueues a visible MV row for low-concurrency (max 3) background official-album resolution.
    /// Already-cached rows return immediately with zero network traffic.
    func enqueueVisible(_ song: Song, repository: YTMusicRepository) {
        guard song.needsOfficialAudioLookup else { return }
        pruneExpiredIfNeeded()
        if let existing = entries[song.videoId], !isExpired(existing, now: Date()) {
            if existing.outcome == .matchedAlbum, let matched = existing.matchedSong {
                if slots[song.videoId]?.resolvedSong?.videoId != matched.videoId {
                    slots[song.videoId]?.resolvedSong = matched
                }
            }
            return
        }
        guard inFlight[song.videoId] == nil else { return }
        if let idx = pendingQueue.firstIndex(where: { $0.song.videoId == song.videoId }) {
            // Move to front (highest visible priority).
            let item = pendingQueue.remove(at: idx)
            pendingQueue.insert(item, at: 0)
        } else {
            pendingQueue.insert((song, repository), at: 0)
            if pendingQueue.count > 60 {
                pendingQueue.removeLast()
            }
        }
        drainPendingQueue()
    }

    /// Removes a scrolled-away row from the pending queue if it hasn't started resolving yet so
    /// fast scrolling over 500+ tracks prioritizes only what the user actually stops to view.
    func markHidden(_ videoId: String) {
        pendingQueue.removeAll { $0.song.videoId == videoId }
    }

    /// Single-flight resolution used by progressive list workers, `PlayerController` hot-swap, and
    /// `ChartsService`. Returns the verified official album `Song`, or `nil` if none passed.
    func resolve(_ song: Song, repository: YTMusicRepository) async -> Song? {
        guard song.needsOfficialAudioLookup else { return nil }
        await restoreTask?.value
        pruneExpiredIfNeeded()

        let now = Date()
        if var existing = entries[song.videoId], !isExpired(existing, now: now) {
            existing.lastAccessedAt = now
            entries[song.videoId] = existing
            if existing.outcome == .matchedAlbum, let matched = existing.matchedSong,
               !matched.isVideo, matched.videoId != song.videoId {
                updateSlot(for: song.videoId, to: matched)
                return matched
            }
            return nil
        }

        if let running = inFlight[song.videoId] {
            return await running.value
        }

        let task = Task<Song?, Never> { [weak self] in
            let matcher = TrackMatcherVersions()
            let resolved = await repository.resolveAudio(for: song, using: matcher, force: true)
            let matched: Song? = (!resolved.isVideo && resolved.videoId != song.videoId) ? resolved : nil
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.inFlight[song.videoId] = nil
                self.recordResult(sourceVideoId: song.videoId, matched: matched)
            }
            return matched
        }
        inFlight[song.videoId] = task
        return await task.value
    }

    private func drainPendingQueue() {
        while activeWorkerCount < Self.maxConcurrentLookups, !pendingQueue.isEmpty {
            let next = pendingQueue.removeFirst()
            guard !hasFreshDecision(for: next.song.videoId), inFlight[next.song.videoId] == nil else {
                continue
            }
            activeWorkerCount += 1
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.activeWorkerCount = max(0, self.activeWorkerCount - 1)
                    self.drainPendingQueue()
                }
                _ = await self.resolve(next.song, repository: next.repository)
            }
        }
    }

    private func recordResult(sourceVideoId: String, matched: Song?) {
        let now = Date()
        let entry = Entry(
            sourceVideoId: sourceVideoId,
            outcome: matched != nil ? .matchedAlbum : .noAlbumFound,
            matchedSong: matched,
            cachedAt: now,
            lastAccessedAt: now
        )
        entries[sourceVideoId] = entry
        if let matched {
            updateSlot(for: sourceVideoId, to: matched)
        }
        enforceCapacityLimit()
        schedulePersist()
    }

    private func updateSlot(for sourceVideoId: String, to matched: Song?) {
        if let slot = slots[sourceVideoId] {
            if slot.resolvedSong != matched {
                slot.resolvedSong = matched
            }
        }
    }

    // MARK: - Maintenance, Expiration & Manual Clear

    /// Lightweight startup / list-reload sweep removing expired entries and enforcing LRU cap.
    func pruneExpiredIfNeeded(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPruneAt) >= Self.pruneThrottle else { return }
        lastPruneAt = now
        var changed = false
        for (key, entry) in entries where isExpired(entry, now: now) {
            entries.removeValue(forKey: key)
            slots[key]?.resolvedSong = nil
            changed = true
        }
        if enforceCapacityLimit() {
            changed = true
        }
        if changed {
            schedulePersist()
        }
    }

    /// Manually clears all persisted & in-memory audio-version matches (called from Settings ->
    /// Clear Cache).
    func clearAll() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        pendingQueue.removeAll()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        entries.removeAll()
        for slot in slots.values where slot.resolvedSong != nil {
            slot.resolvedSong = nil
        }
        if let url = Self.cacheFileURL {
            Self.diskQueue.async {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func isExpired(_ entry: Entry, now: Date) -> Bool {
        let ttl = entry.outcome == .matchedAlbum ? Self.matchedTTL : Self.notFoundTTL
        return now.timeIntervalSince(entry.cachedAt) > ttl
    }

    @discardableResult
    private func enforceCapacityLimit() -> Bool {
        guard entries.count > Self.maxEntries else { return false }
        let sortedKeys = entries.values
            .sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            .map(\.sourceVideoId)
        let overflow = entries.count - Self.maxEntries
        for key in sortedKeys.prefix(overflow) {
            entries.removeValue(forKey: key)
        }
        return true
    }

    private func pruneOldestSlots() {
        let dropCount = 400
        var removed = 0
        var kept: [String] = []
        kept.reserveCapacity(slotOrder.count)
        for key in slotOrder {
            if removed < dropCount {
                if slots.removeValue(forKey: key) != nil { removed += 1 }
            } else {
                kept.append(key)
            }
        }
        slotOrder = kept
    }

    // MARK: - Off-Main Persistence

    private func restoreFromDisk() async {
        let url = Self.cacheFileURL
        let expectedVersion = Self.currentAppVersion
        let expectedSchema = Self.schemaVersion
        let result: (entries: [String: Entry], needsRewrite: Bool) = await Task.detached(priority: .utility) {
            guard let url,
                  let data = try? Data(contentsOf: url),
                  let envelope = try? JSONDecoder().decode(StoreEnvelope.self, from: data) else {
                return ([:], false)
            }
            // Version-coupled invalidation: app upgrade or matching-rule schema bump wipes old cache.
            guard envelope.schemaVersion == expectedSchema,
                  envelope.appVersion == expectedVersion else {
                try? FileManager.default.removeItem(at: url)
                return ([:], false)
            }
            let now = Date()
            var kept: [String: Entry] = [:]
            kept.reserveCapacity(min(envelope.entries.count, AudioVersionMatchCache.maxEntries))
            var dropped = false
            for (key, entry) in envelope.entries {
                let ttl = entry.outcome == .matchedAlbum
                    ? AudioVersionMatchCache.matchedTTL
                    : AudioVersionMatchCache.notFoundTTL
                if now.timeIntervalSince(entry.cachedAt) <= ttl {
                    kept[key] = entry
                } else {
                    dropped = true
                }
            }
            if kept.count > AudioVersionMatchCache.maxEntries {
                let sorted = kept.values.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
                let overflow = kept.count - AudioVersionMatchCache.maxEntries
                for item in sorted.prefix(overflow) {
                    kept.removeValue(forKey: item.sourceVideoId)
                }
                dropped = true
            }
            return (kept, dropped)
        }.value

        if !result.entries.isEmpty {
            for (key, entry) in result.entries where entries[key] == nil {
                entries[key] = entry
                if entry.outcome == .matchedAlbum, let matched = entry.matchedSong,
                   !matched.isVideo, matched.videoId != key {
                    updateSlot(for: key, to: matched)
                }
            }
        }
        lastPruneAt = Date()
        if result.needsRewrite {
            schedulePersist()
        }
    }

    private func schedulePersist() {
        persistWorkItem?.cancel()
        let snapshot = StoreEnvelope(
            schemaVersion: Self.schemaVersion,
            appVersion: Self.currentAppVersion,
            entries: entries
        )
        guard let url = Self.cacheFileURL else { return }
        let item = DispatchWorkItem {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
        persistWorkItem = item
        Self.diskQueue.asyncAfter(deadline: .now() + 0.6, execute: item)
    }
}
