import BitChordCore
import Foundation

/// Memory + UserDefaults cache and in-flight request deduplicator for lossless plugin lookups.
///
/// Keyed by normalized `title + artist + duration` so replaying or reopening the same track hits
/// the cached stream without re-querying external plugins (e.g. Muzo Data), and tracks confirmed
/// absent from the catalogue are negatively cached for 24 hours so retries and skips never hammer
/// plugin API quotas.
public final class LosslessResolutionCache: @unchecked Sendable {
    public static let shared = LosslessResolutionCache()

    /// Short in-memory negative-dedup TTL (90 s) for confirmed catalogue misses: never persisted to
    /// disk so temporary network/catalogue glitches never block a track on subsequent launches.
    public static let negativeTTL: TimeInterval = 90
    /// Fallback TTL for cached positive streams that do not declare an `expiresAt` timestamp.
    public static let positiveDefaultTTL: TimeInterval = 12 * 60 * 60

    public enum LookupResult: Sendable {
        case hit(stream: ResolvedStream, pluginName: String)
        case noMatch(pluginNames: [String])
        case miss
    }

    public struct CoalescedAnswer: Sendable {
        public var sourceDisplayName: String?
        public var stream: ResolvedStream?

        public init(sourceDisplayName: String? = nil, stream: ResolvedStream? = nil) {
            self.sourceDisplayName = sourceDisplayName
            self.stream = stream
        }
    }

    private struct PositiveRecord: Codable, Sendable {
        var stream: ResolvedStream
        var pluginName: String
        var cachedAt: Date
    }

    private struct NegativeRecord: Codable, Sendable {
        var sourceFingerprint: String
        var pluginNames: [String]
        var cachedAt: Date
    }

    private enum Entry: Codable, Sendable {
        case hit(PositiveRecord)
        case noMatch(NegativeRecord)

        var cachedAt: Date {
            switch self {
            case .hit(let r): return r.cachedAt
            case .noMatch(let r): return r.cachedAt
            }
        }
    }

    private static let defaultsKey = "BitChord.LosslessResolutionCache.v1"
    private static let maxEntries = 400

    private let lock = NSLock()
    private let persistsToStandardDefaults: Bool
    private var entries: [String: Entry] = [:]
    private let coalescer = InFlightCoalescer()

    public init(persistsToStandardDefaults: Bool = true) {
        self.persistsToStandardDefaults = persistsToStandardDefaults
        if persistsToStandardDefaults,
           let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            // Only restore positive stream records; never carry negative misses across app launches.
            self.entries = decoded.filter {
                if case .hit = $0.value { return true }
                return false
            }
        }
    }

    // MARK: - Keying

    /// Canonical key from normalized `title + artist + duration`. Uses pure Unicode folding and
    /// whitespace collapsing (no regular expressions).
    public static func normalizedKey(title: String, artist: String, durationSec: Int?) -> String {
        let t = normalizeText(title)
        let a = normalizeText(artist)
        let d = durationSec.map { String(max(0, $0)) } ?? "-"
        return "\(t)|\(a)|\(d)"
    }

    public static func sourceFingerprint(of sources: [MusicSource]) -> String {
        sources.map(\.configId).sorted().joined(separator: ",")
    }

    private static func normalizeText(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return "" }
        return folded
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Candidate lookup keys: exact duration first, then ±1 s tolerance to absorb rounding between
    /// metadata duration and AVFoundation's measured duration.
    private static func candidateKeys(for target: TrackMatcher.Target) -> [String] {
        let exact = normalizedKey(title: target.title, artist: target.artist, durationSec: target.durationSec)
        guard let sec = target.durationSec, sec > 0 else { return [exact] }
        return [
            exact,
            normalizedKey(title: target.title, artist: target.artist, durationSec: sec - 1),
            normalizedKey(title: target.title, artist: target.artist, durationSec: sec + 1),
        ]
    }

    // MARK: - Cache Operations

    public func lookup(
        target: TrackMatcher.Target,
        activeConfigIds: Set<String>,
        sourceFingerprint: String,
        now: Date = Date()
    ) -> LookupResult {
        let keys = Self.candidateKeys(for: target)
        var dirty = false
        let result: LookupResult = lock.withLock {
            for key in keys {
                guard let entry = entries[key] else { continue }
                switch entry {
                case .hit(let record):
                    if isPositiveValid(record, activeConfigIds: activeConfigIds, now: now) {
                        return .hit(stream: record.stream, pluginName: record.pluginName)
                    }
                    entries.removeValue(forKey: key)
                    dirty = true
                case .noMatch(let record):
                    if now.timeIntervalSince(record.cachedAt) < Self.negativeTTL {
                        if record.sourceFingerprint == sourceFingerprint {
                            return .noMatch(pluginNames: record.pluginNames)
                        }
                        // Enabled sources changed since this miss was recorded; treat as miss.
                        continue
                    }
                    entries.removeValue(forKey: key)
                    dirty = true
                }
            }
            return .miss
        }
        if dirty { persistAsync() }
        return result
    }

    public func storeHit(
        stream: ResolvedStream,
        pluginName: String,
        for target: TrackMatcher.Target,
        now: Date = Date()
    ) {
        let primary = Self.normalizedKey(title: target.title, artist: target.artist, durationSec: target.durationSec)
        let record = PositiveRecord(stream: stream, pluginName: pluginName, cachedAt: now)
        lock.withLock {
            entries[primary] = .hit(record)
            if let streamDur = stream.durationSeconds, streamDur != target.durationSec {
                let secondary = Self.normalizedKey(title: target.title, artist: target.artist, durationSec: streamDur)
                entries[secondary] = .hit(record)
            }
            pruneLocked(now: now)
        }
        persistAsync()
    }

    public func storeNoMatch(
        for target: TrackMatcher.Target,
        sourceFingerprint: String,
        pluginNames: [String],
        now: Date = Date()
    ) {
        guard !sourceFingerprint.isEmpty else { return }
        let key = Self.normalizedKey(title: target.title, artist: target.artist, durationSec: target.durationSec)
        let record = NegativeRecord(sourceFingerprint: sourceFingerprint, pluginNames: pluginNames, cachedAt: now)
        lock.withLock {
            // Never overwrite a valid positive hit with a miss.
            if case .hit(let existing)? = entries[key],
               now.timeIntervalSince(existing.cachedAt) < Self.positiveDefaultTTL {
                return
            }
            entries[key] = .noMatch(record)
            pruneLocked(now: now)
        }
        // Intentionally kept in-memory only (90 s): never permanently persist misses to disk.
    }

    public func invalidate(for target: TrackMatcher.Target) {
        let keys = Self.candidateKeys(for: target)
        let removed: Bool = lock.withLock {
            var changed = false
            for key in keys where entries.removeValue(forKey: key) != nil {
                changed = true
            }
            return changed
        }
        if removed { persistAsync() }
    }

    public func invalidate(url: URL) {
        let removed: Bool = lock.withLock {
            let before = entries.count
            entries = entries.filter { _, entry in
                if case .hit(let record) = entry { return record.stream.url != url }
                return true
            }
            return entries.count != before
        }
        if removed { persistAsync() }
    }

    public func clearNegativeCache() {
        let removed: Bool = lock.withLock {
            let before = entries.count
            entries = entries.filter { _, entry in
                if case .noMatch = entry { return false }
                return true
            }
            return entries.count != before
        }
        if removed { persistAsync() }
    }

    public func clearAll() {
        lock.withLock { entries.removeAll() }
        persistAsync()
    }

    // MARK: - In-Flight Request Deduplication

    /// Coalesces concurrent lossless lookups for the same key so rapid skips, duplicate triggers,
    /// or overlapping start/upgrade calls share one single plugin query.
    public func coalesce(
        key: String,
        operation: @escaping @Sendable () async throws -> CoalescedAnswer
    ) async throws -> CoalescedAnswer {
        try await coalescer.run(key: key, operation: operation)
    }

    // MARK: - Internals

    private func isPositiveValid(_ record: PositiveRecord, activeConfigIds: Set<String>, now: Date) -> Bool {
        if let configId = record.stream.sourceConfigId, !activeConfigIds.contains(configId) {
            return false
        }
        if record.stream.url.isFileURL {
            guard FileManager.default.fileExists(atPath: record.stream.url.path) else { return false }
        }
        if record.stream.expiresAt != nil {
            if record.stream.isExpired(at: now, margin: 60) { return false }
        } else {
            if now.timeIntervalSince(record.cachedAt) >= Self.positiveDefaultTTL { return false }
        }
        return true
    }

    private func pruneLocked(now: Date) {
        entries = entries.filter { _, entry in
            switch entry {
            case .hit(let record):
                if record.stream.expiresAt != nil { return !record.stream.isExpired(at: now, margin: 60) }
                return now.timeIntervalSince(record.cachedAt) < Self.positiveDefaultTTL
            case .noMatch(let record):
                return now.timeIntervalSince(record.cachedAt) < Self.negativeTTL
            }
        }
        if entries.count > Self.maxEntries {
            let sorted = entries.sorted { $0.value.cachedAt > $1.value.cachedAt }
            entries = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.maxEntries).map { ($0.key, $0.value) })
        }
    }

    private func persistAsync() {
        guard persistsToStandardDefaults else { return }
        // Persist ONLY positive stream URLs — failures/misses are never written to disk.
        let snapshot: [String: Entry] = lock.withLock {
            entries.filter {
                if case .hit = $0.value { return true }
                return false
            }
        }
        let key = Self.defaultsKey
        DispatchQueue.global(qos: .utility).async {
            if let encoded = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(encoded, forKey: key)
            }
        }
    }
}

/// Actor that merges concurrent lookups for the same key without tearing down the underlying work
/// when a single caller cancels its wait.
private actor InFlightCoalescer {
    private var tasks: [String: Task<Result<LosslessResolutionCache.CoalescedAnswer, Error>, Never>] = [:]

    func run(
        key: String,
        operation: @escaping @Sendable () async throws -> LosslessResolutionCache.CoalescedAnswer
    ) async throws -> LosslessResolutionCache.CoalescedAnswer {
        if Task.isCancelled { throw CancellationError() }
        let shared: Task<Result<LosslessResolutionCache.CoalescedAnswer, Error>, Never>
        if let existing = tasks[key] {
            SourcesLog.d("in-flight lossless lookup coalesced for key=\(key)")
            shared = existing
        } else {
            let task = Task<Result<LosslessResolutionCache.CoalescedAnswer, Error>, Never> {
                do {
                    return .success(try await operation())
                } catch {
                    return .failure(error)
                }
            }
            tasks[key] = task
            shared = task
            Task { [weak self] in
                _ = await task.value
                await self?.clearIfMatching(key: key, task: task)
            }
        }

        let gate = ResumeOnce<Result<LosslessResolutionCache.CoalescedAnswer, Error>>()
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<LosslessResolutionCache.CoalescedAnswer, Error>, Never>) in
                gate.install(continuation)
                Task { gate.resume(with: await shared.value) }
            }
        } onCancel: {
            gate.resume(with: .failure(CancellationError()))
        }
        return try outcome.get()
    }

    private func clearIfMatching(
        key: String,
        task: Task<Result<LosslessResolutionCache.CoalescedAnswer, Error>, Never>
    ) {
        if tasks[key] == task {
            tasks.removeValue(forKey: key)
        }
    }
}
