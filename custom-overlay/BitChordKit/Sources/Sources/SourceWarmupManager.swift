import BitChordCore
import Foundation

/// Persisted lightweight optimistic capability & health record for one enabled music source.
public struct CachedSourceCapability: Codable, Hashable, Sendable {
    public var configId: String
    public var baseUrl: String
    public var displayName: String
    public var supportsLossless: Bool
    public var supportsHiRes: Bool
    public var healthDetail: String?
    public var latencyMs: Int
    public var lastCheckedAt: Date

    public init(
        configId: String,
        baseUrl: String,
        displayName: String,
        supportsLossless: Bool,
        supportsHiRes: Bool,
        healthDetail: String?,
        latencyMs: Int,
        lastCheckedAt: Date
    ) {
        self.configId = configId
        self.baseUrl = baseUrl
        self.displayName = displayName
        self.supportsLossless = supportsLossless
        self.supportsHiRes = supportsHiRes
        self.healthDetail = healthDetail
        self.latencyMs = latencyMs
        self.lastCheckedAt = lastCheckedAt
    }
}

/// Manages non-blocking background pre-warming of enabled audio sources, optimistic local
/// capability caching, single-flight wakeup deduplication, and session-scoped health / latency
/// scoring so BitChord starts playback immediately while lossless upgrades stay fast and reliable.
public final class SourceWarmupManager: @unchecked Sendable {
    public static let shared = SourceWarmupManager()

    /// Session-scoped runtime health for a source during the current app launch.
    public enum RuntimeHealth: Sendable {
        case healthy(detail: String?, latencyMs: Int, updatedAt: Date)
        /// Temporarily degraded (timeout / HTTP 5xx / 429); penalized for a short window.
        case degraded(reason: String, penalizedUntil: Date)
        /// Explicitly rejected or `SESSION EXPIRED` / HTTP 401 / 403; skipped for this launch
        /// unless manually refreshed in Settings or all other sources are unavailable.
        case expiredOrRejected(reason: String, at: Date)
    }

    private static let optimisticCacheKey = "BitChord.SourceOptimisticCache.v1"
    private static let lastAppVersionKey = "BitChord.SourceWarmup.LastAppVersion.v1"
    /// Per-source deadline during background pre-warming so one stalled server never holds warmup.
    private static let prewarmProbeTimeout: TimeInterval = 6.5
    /// Temporary penalty duration for timeouts / HTTP 5xx / 429 rate limits.
    private static let degradedPenaltyDuration: TimeInterval = 120
    /// Optimistic cache validity horizon (7 days; refreshed silently in background on every launch).
    private static let optimisticCacheTTL: TimeInterval = 7 * 24 * 60 * 60

    private let lock = NSLock()
    private var optimisticCache: [String: CachedSourceCapability] = [:]
    private var runtimeHealth: [String: RuntimeHealth] = [:]
    private var activePrewarmTask: Task<Bool, Never>?
    private var isWarming = false
    private var firstHealthyReadyThisCycle = false
    private var firstHealthyWaiters: [CheckedContinuation<Bool, Never>] = []
    private var firstHealthyCallbacks: [@MainActor @Sendable (String) -> Void] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.optimisticCacheKey),
           let decoded = try? JSONDecoder().decode([String: CachedSourceCapability].self, from: data) {
            let now = Date()
            optimisticCache = decoded.filter { now.timeIntervalSince($0.value.lastCheckedAt) < Self.optimisticCacheTTL }
        }
    }

    // MARK: - App Version / Post-Update Reset

    /// Checks whether `CFBundleShortVersionString` or `CFBundleVersion` changed since the last
    /// launch. When updated (e.g. via SideStore), clears potentially stale source session /
    /// optimistic / lossless-negative caches so a fresh full pre-warm runs — while preserving all
    /// user playlists, settings, and lyrics caches.
    @discardableResult
    public func handleAppUpdateIfNeeded(bundle: Bundle = .main) -> Bool {
        let short = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        let stamp = "\(short)(\(build))"
        guard !stamp.isEmpty && stamp != "()" else { return false }

        let previous = UserDefaults.standard.string(forKey: Self.lastAppVersionKey)
        if previous == stamp {
            return false
        }
        UserDefaults.standard.set(stamp, forKey: Self.lastAppVersionKey)
        guard previous != nil else {
            // First install with this tracker: keep any existing configs intact and allow normal warmup.
            return false
        }
        SourcesLog.i("prewarm: detected app update \(previous ?? "?") → \(stamp); clearing stale source session & negative caches")
        lock.withLock {
            optimisticCache.removeAll()
            runtimeHealth.removeAll()
        }
        UserDefaults.standard.removeObject(forKey: Self.optimisticCacheKey)
        LosslessResolutionCache.shared.clearAll()
        return true
    }

    // MARK: - Non-Blocking Single-Flight Pre-warming

    /// Launches (or joins an already-running) non-blocking background pre-warm that probes ONLY
    /// currently **enabled** server-backed sources in parallel. Disabled sources are never probed
    /// at launch (they are checked only when the user opens Settings → Sources).
    ///
    /// As soon as the *first* enabled source reports healthy, `onFirstHealthyReady` fires on
    /// `MainActor` so any playing track that started during a cold post-update window immediately
    /// hands off to lossless upgrade without waiting for slower sources.
    @discardableResult
    public func prewarmEnabledSources(
        registry: SourceRegistry,
        reason: String,
        forceRefresh: Bool = false,
        onFirstHealthyReady: (@MainActor @Sendable (String) -> Void)? = nil
    ) -> Task<Bool, Never> {
        let existingTask: Task<Bool, Never>? = lock.withLock {
            if let onFirstHealthyReady {
                firstHealthyCallbacks.append(onFirstHealthyReady)
            }
            return activePrewarmTask
        }
        if let existingTask {
            SourcesLog.d("prewarm(\(reason)): joining in-flight single-flight pre-warm task")
            return existingTask
        }

        let enabledConfigs = registry.active().compactMap { source -> (MusicSource, SourceConfig)? in
            guard let config = source.config, config.enabled, config.kind.needsServer, config.isComplete else { return nil }
            return (source, config)
        }
        guard !enabledConfigs.isEmpty else {
            let emptyTask = Task<Bool, Never> { false }
            lock.withLock { firstHealthyCallbacks.removeAll() }
            return emptyTask
        }

        let task = Task.detached(priority: .userInitiated) { [self] () -> Bool in
            let started = ContinuousClock.now
            SourcesLog.i("prewarm(\(reason)): starting parallel probe for \(enabledConfigs.count) enabled source(s) (forceRefresh=\(forceRefresh))")

            if forceRefresh {
                await registry.clearCompletedTrackCalls()
                self.clearRuntimePenalties()
            }

            let anyHealthy = await withTaskGroup(of: (String, String, SourceHealth, Int).self) { group in
                for (source, config) in enabledConfigs {
                    group.addTask(priority: .userInitiated) {
                        let probeStart = ContinuousClock.now
                        let health: SourceHealth
                        if let probed = await Self.probeWithDeadline(Self.prewarmProbeTimeout, source: source) {
                            health = probed
                        } else {
                            health = .unreachable("Timed out (\(Int(Self.prewarmProbeTimeout))s)")
                        }
                        let elapsedMs = Int(TrackLog.ms(since: probeStart))
                        return (config.id, config.displayName, health, elapsedMs)
                    }
                }

                var foundHealthy = false
                for await (configId, displayName, health, elapsedMs) in group {
                    let config = enabledConfigs.first(where: { $0.1.id == configId })?.1
                    self.applyProbeResult(
                        configId: configId,
                        displayName: displayName,
                        baseUrl: config?.baseUrl ?? "",
                        kind: config?.kind ?? .addon,
                        health: health,
                        latencyMs: elapsedMs
                    )
                    if health.isOk {
                        SourcesLog.i("prewarm(\(reason)): \(displayName) READY in \(elapsedMs)ms")
                        if !foundHealthy {
                            foundHealthy = true
                            self.notifyFirstHealthyReady(sourceName: displayName)
                        }
                    } else {
                        SourcesLog.w("prewarm(\(reason)): \(displayName) UNHEALTHY in \(elapsedMs)ms — \(Self.healthReason(health))")
                    }
                }
                return foundHealthy
            }

            let totalMs = Int(TrackLog.ms(since: started))
            SourcesLog.i("prewarm(\(reason)): finished in \(totalMs)ms (anyHealthy=\(anyHealthy))")
            self.finishPrewarmCycle(anyHealthy: anyHealthy)
            return anyHealthy
        }

        lock.withLock {
            isWarming = true
            firstHealthyReadyThisCycle = false
            activePrewarmTask = task
        }
        return task
    }

    /// If the app has NO optimistic capability cache (e.g. right after an app update) and a
    /// background pre-warm is currently running, waits cleanly (Single-Flight) until the first
    /// enabled source wakes up or `timeout` elapses — instead of letting the first track fail fast.
    /// When an optimistic cache already exists (normal launches), returns `true` in 0 ms!
    public func awaitFirstReadyIfCold(enabledConfigIds: [String], timeout: TimeInterval = 4.0) async -> Bool {
        let decision: (needsWait: Bool, hasKnownReady: Bool) = lock.withLock {
            let hasWarmOrOptimistic = enabledConfigIds.contains { id in
                if case .healthy? = runtimeHealth[id] { return true }
                if optimisticCache[id] != nil { return true }
                return false
            }
            if hasWarmOrOptimistic || firstHealthyReadyThisCycle {
                return (false, true)
            }
            return (isWarming, false)
        }
        if !decision.needsWait {
            return decision.hasKnownReady
        }
        SourcesLog.d("prewarm: track started while sources are cold; awaiting first healthy enabled source (up to \(String(format: "%.1f", timeout))s)")
        let waited = await withTaskGroup(of: Bool.self) { group in
            group.addTask { [self] in
                await self.waitForFirstHealthySignal()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
        return waited
    }

    private func waitForFirstHealthySignal() async -> Bool {
        await withCheckedContinuation { continuation in
            let alreadyDone: Bool? = lock.withLock {
                if firstHealthyReadyThisCycle { return true }
                if !isWarming { return false }
                firstHealthyWaiters.append(continuation)
                return nil
            }
            if let alreadyDone {
                continuation.resume(returning: alreadyDone)
            }
        }
    }

    private func notifyFirstHealthyReady(sourceName: String) {
        let (waiters, callbacks): ([CheckedContinuation<Bool, Never>], [@MainActor @Sendable (String) -> Void]) = lock.withLock {
            firstHealthyReadyThisCycle = true
            let w = firstHealthyWaiters
            firstHealthyWaiters.removeAll()
            let c = firstHealthyCallbacks
            firstHealthyCallbacks.removeAll()
            return (w, c)
        }
        for waiter in waiters {
            waiter.resume(returning: true)
        }
        if !callbacks.isEmpty {
            Task { @MainActor in
                for callback in callbacks {
                    callback(sourceName)
                }
            }
        }
    }

    private func finishPrewarmCycle(anyHealthy: Bool) {
        let waiters: [CheckedContinuation<Bool, Never>] = lock.withLock {
            isWarming = false
            activePrewarmTask = nil
            firstHealthyCallbacks.removeAll()
            let w = firstHealthyWaiters
            firstHealthyWaiters.removeAll()
            return w
        }
        for waiter in waiters {
            waiter.resume(returning: anyHealthy)
        }
    }

    // MARK: - Runtime Health & Optimistic Cache Recording

    public func applyProbeResult(
        configId: String,
        displayName: String,
        baseUrl: String,
        kind: SourceKind,
        health: SourceHealth,
        latencyMs: Int
    ) {
        switch health {
        case .ok(let detail):
            recordSuccess(
                configId: configId,
                displayName: displayName,
                baseUrl: baseUrl,
                detail: detail,
                latencyMs: latencyMs,
                supportsLossless: kind.canServeLossless,
                supportsHiRes: kind.canServeLossless
            )
        case .rejected(let reason):
            recordFailure(configId: configId, displayName: displayName, reason: reason, isSessionExpiredOrAuth: true)
        case .unreachable(let reason):
            let expired = Self.isSessionExpiredMessage(reason)
            recordFailure(configId: configId, displayName: displayName, reason: reason, isSessionExpiredOrAuth: expired)
        }
    }

    public func recordSuccess(
        configId: String,
        displayName: String,
        baseUrl: String,
        detail: String?,
        latencyMs: Int,
        supportsLossless: Bool = true,
        supportsHiRes: Bool = true
    ) {
        let now = Date()
        let entry = CachedSourceCapability(
            configId: configId,
            baseUrl: baseUrl,
            displayName: displayName,
            supportsLossless: supportsLossless,
            supportsHiRes: supportsHiRes,
            healthDetail: detail,
            latencyMs: max(latencyMs, 1),
            lastCheckedAt: now
        )
        lock.withLock {
            runtimeHealth[configId] = .healthy(detail: detail, latencyMs: max(latencyMs, 1), updatedAt: now)
            optimisticCache[configId] = entry
        }
        persistOptimisticCacheAsync()
    }

    public func recordFailure(
        configId: String,
        displayName: String,
        reason: String,
        isSessionExpiredOrAuth: Bool
    ) {
        let now = Date()
        let isExpired = isSessionExpiredOrAuth || Self.isSessionExpiredMessage(reason)
        lock.withLock {
            if isExpired {
                runtimeHealth[configId] = .expiredOrRejected(reason: reason, at: now)
                optimisticCache.removeValue(forKey: configId)
            } else {
                runtimeHealth[configId] = .degraded(reason: reason, penalizedUntil: now.addingTimeInterval(Self.degradedPenaltyDuration))
            }
        }
        if isExpired {
            SourcesLog.w("health: \(displayName) marked SESSION-EXPIRED/REJECTED for this launch (\(reason))")
            persistOptimisticCacheAsync()
        } else {
            SourcesLog.w("health: \(displayName) demoted for \(Int(Self.degradedPenaltyDuration))s (\(reason))")
        }
    }

    public func clearRuntimePenalties() {
        lock.withLock {
            runtimeHealth = runtimeHealth.filter { _, value in
                if case .healthy = value { return true }
                return false
            }
        }
    }

    public func clearPenalty(for configId: String) {
        lock.withLock {
            if case .healthy? = runtimeHealth[configId] { return }
            runtimeHealth.removeValue(forKey: configId)
        }
    }

    /// Snapshot of currently known source health (live runtime health first, falling back to
    /// optimistic cache) so Settings → Sources displays ready status immediately without blank wait.
    public func cachedHealthSnapshot() -> [String: SourceHealth] {
        let now = Date()
        return lock.withLock {
            var map: [String: SourceHealth] = [:]
            for (id, cached) in optimisticCache where now.timeIntervalSince(cached.lastCheckedAt) < Self.optimisticCacheTTL {
                map[id] = .ok(detail: cached.healthDetail)
            }
            for (id, state) in runtimeHealth {
                switch state {
                case .healthy(let detail, _, _):
                    map[id] = .ok(detail: detail)
                case .degraded(let reason, let until):
                    if until > now { map[id] = .unreachable(reason) }
                case .expiredOrRejected(let reason, _):
                    map[id] = .rejected(reason)
                }
            }
            return map
        }
    }

    /// Orders candidate lossless sources for concurrent racing while respecting the user's source
    /// priority:
    /// - `primary`: healthy or not-yet-penalized sources in user preference order (never slowed down
    ///   by expired/timed-out sources).
    /// - `degraded`: temporarily timed-out/5xx sources kept as fallback only if `primary` misses.
    /// - `expiredOrRejected` sources are skipped for this session unless no other source exists.
    public func partitionForRacing(_ sources: [MusicSource]) -> (primary: [MusicSource], degraded: [MusicSource]) {
        let now = Date()
        return lock.withLock {
            var healthy: [MusicSource] = []
            var degraded: [MusicSource] = []
            var expired: [MusicSource] = []
            for source in sources {
                switch runtimeHealth[source.configId] {
                case .healthy?, nil:
                    healthy.append(source)
                case .degraded(_, let until)?:
                    if until > now {
                        degraded.append(source)
                    } else {
                        healthy.append(source)
                    }
                case .expiredOrRejected?:
                    expired.append(source)
                }
            }
            if healthy.isEmpty && degraded.isEmpty {
                // Every single enabled source failed earlier: still allow a last-chance attempt.
                return (expired, [])
            }
            return (healthy, degraded)
        }
    }

    public func isSessionExpiredOrRejected(_ configId: String) -> Bool {
        lock.withLock {
            if case .expiredOrRejected? = runtimeHealth[configId] { return true }
            return false
        }
    }

    public static func isSessionExpiredMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        let markers = [
            "session expired",
            "session_expired",
            "token expired",
            "invalid session",
            "expired session",
            "unauthorized",
            "http 401",
            "http 403",
            "forbidden",
            "not supported on ios"
        ]
        return markers.contains { lower.contains($0) }
    }

    // MARK: - Helpers

    private static func healthReason(_ health: SourceHealth) -> String {
        switch health {
        case .ok(let detail): return detail ?? "ok"
        case .rejected(let reason): return "rejected: \(reason)"
        case .unreachable(let reason): return "unreachable: \(reason)"
        }
    }

    private static func probeWithDeadline(_ seconds: TimeInterval, source: MusicSource) async -> SourceHealth? {
        await withTaskGroup(of: SourceHealth?.self) { group in
            group.addTask(priority: .userInitiated) {
                await source.health()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private func persistOptimisticCacheAsync() {
        let snapshot: [String: CachedSourceCapability] = lock.withLock { optimisticCache }
        let key = Self.optimisticCacheKey
        DispatchQueue.global(qos: .utility).async {
            if let encoded = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(encoded, forKey: key)
            }
        }
    }
}
