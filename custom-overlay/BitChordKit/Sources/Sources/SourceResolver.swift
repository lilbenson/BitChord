import Foundation
import BitChordCore

// Ports data/sources/SourceResolver.kt, plus the playback race Android ran in
// PlaybackService.resolveWithModulePriority (so this type can be the app's one StreamResolving).
//
// Android derived the request inside (`requestForNow()` read the settings and the connection);
// here every entry point takes Core's StreamRequest, which the caller builds with
// `AppSettings.playbackStreamRequest(for:)` or `.downloadStreamRequest`.

public enum SourceResolutionError: LocalizedError, Equatable {
    /// Nothing enabled could serve the track, and there was no YouTube resolver to fall back to.
    case noSource(String)

    public var errorDescription: String? {
        switch self {
        case .noSource(let title): return "No source could play '\(title)'"
        }
    }
}

/// Turns a queued track into an openable stream, using whichever source can best serve it.
///
/// Two things happen here that no single ``MusicSource`` does: the quality question is answered
/// once, from the request, and the order is applied — a track is pinned to the source that produced
/// it, but a pin is a starting point: with lossless asked for, a higher-ranked source that can serve
/// the same recording bit-exact goes first, and a source that fails is stepped over.
///
/// Whether another source *has* the same recording is ``TrackMatcher``'s question, and every search
/// here goes through it, so the library, a playlist, radio and search all substitute on identical
/// terms.
///
/// As a ``StreamResolving`` (``resolveStream(for:request:)``) it is what the app hands Playback and
/// Downloads: source ladder first, YouTube (the injected resolver) as the fallback.
public final class SourceResolver: StreamResolving, @unchecked Sendable {
    private let registry: SourceRegistry
    private let environment: SourceEnvironment
    private let directSourceWait: TimeInterval
    private let aheadSourceWait: TimeInterval
    private let substituteTimeout: TimeInterval
    private let lookupsLock = NSLock()
    /// The ranked sources' lookups a YouTube win left running, by video id; see ``takeStillLooking(_:)``.
    private var stillLooking: [String: Task<ResolvedStream?, Never>] = [:]
    /// Bounded in-memory cache of YouTube track artwork URLs keyed by `videoId`, populated on
    /// `resolveStream(for:)` and picker open so `upgradeFor` can run background cover visual
    /// verification without altering `QualityUpgradeController`.
    private var knownThumbnails: [String: String] = [:]
    private var knownThumbnailOrder: [String] = []
    private static let maxKnownThumbnails = 256

    /// `directSourceWait`, `aheadSourceWait` and `substituteTimeout` replace the caps of the same
    /// names; tests use them to avoid sleeping that long.
    public init(registry: SourceRegistry, directSourceWait: TimeInterval? = nil, aheadSourceWait: TimeInterval? = nil,
                substituteTimeout: TimeInterval? = nil) {
        self.registry = registry
        self.directSourceWait = directSourceWait ?? Self.directSourceWait
        self.aheadSourceWait = aheadSourceWait ?? Self.aheadSourceWait
        self.substituteTimeout = substituteTimeout ?? Self.substituteTimeout
        environment = registry.environment
    }

    // MARK: StreamResolving

    /// The app-facing entry point.
    ///
    /// - A source-backed track (`src:` id) resolves through ``resolve(configId:trackId:target:request:)``,
    ///   then YouTube's matching row (``youtubeFallback(_:)``).
    /// - A YouTube track, for playback, races ``substituteForYouTube(_:request:)`` against YouTube's
    ///   own resolve: the first to produce a stream wins (Android `resolveWithModulePriority`). A
    ///   source's stream has to be sending audio before it counts, as YouTube's has already been
    ///   probed: the race is to sound, not to a URL.
    ///   A YouTube answer that won while ranked sources were still looking comes back
    ///   ``ResolvedStream/belowRequest`` — the signal for Playback's quality upgrade to call
    ///   ``upgradeFor(_:playing:servedBy:request:)`` once audio is running. The sources' lookup is
    ///   not cancelled but handed to that second look (``takeStillLooking(_:)``), which takes its
    ///   answer before searching again.
    ///   With ``StreamRequest/waitsForSources`` YouTube's stream is held instead, for up to
    ///   ``directSourceWait`` after it is ready: a ranked source that answers in that time starts the
    ///   track, ranked sources that find nothing release YouTube's stream at once, and the cap running
    ///   out releases it ``ResolvedStream/belowRequest``.
    /// - A download (`request.purpose == .download`) asks ``forDownload(_:request:)`` first.
    public func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        rememberThumbnail(song.thumbnailUrl, for: song.videoId)
        let target = TrackMatcher.targetOf(song)
        if let key = SourceRegistry.parseTrackKey(song.videoId) {
            if request.purpose == .download, request.permittedSources == [.youtube],
               let stream = try await youtubeFallback(target) {
                return stream
            }
            if let stream = try await resolve(configId: key.configId, trackId: key.trackId, target: target, request: request) {
                return stream
            }
            if let stream = try await youtubeFallback(target) { return stream }
            throw SourceResolutionError.noSource(song.title)
        }
        if request.purpose == .download {
            if let stream = try await withTimeout(Self.downloadLookupTimeout, { try await self.forDownload(target, request: request) }) ?? nil {
                return stream
            }
            return try await youTube(song, request: request)
        }
        return try await raceYouTube(song, target: target, request: request)
    }

    private func youTube(_ song: Song, request: StreamRequest) async throws -> ResolvedStream {
        guard let resolver = environment.youTubeStreams else { throw SourceResolutionError.noSource(song.title) }
        return try await resolver.resolveStream(for: song, request: request)
    }

    /// First past the post between the ranked sources and YouTube's own walk.
    private func raceYouTube(_ song: Song, target: TrackMatcher.Target, request: StreamRequest) async throws -> ResolvedStream {
        guard let resolver = environment.youTubeStreams else {
            if let stream = try await substituteForYouTube(target, request: request) { return stream }
            throw SourceResolutionError.noSource(song.title)
        }
        guard canSubstituteForYouTube(request), !target.isVideo, target.title.nonBlank != nil else {
            return try await resolver.resolveStream(for: song, request: request)
        }
        enum Leg: Sendable {
            case substitute(ResolvedStream?)
            case youTube(Result<ResolvedStream, Error>)
            case waitedLongEnough
        }
        let started = ContinuousClock.now
        func note(_ what: String) {
            SourcesLog.d("race for '\(target.title)': \(what) at \(TrackLog.ms(since: started))ms")
        }
        // Queue only's look at a track ahead: nobody is waiting to hear it, so the ranked sources
        // get as long as a slow catalogue needs (a cold lossless file can take an add-on well past
        // the play-time limits) for the track to start on their copy.
        let ahead = request.waitsForSources && request.readsAheadFromSources
        // Ahead, the hold is counted from the race's start, as the sources' limit is, and runs out
        // before it: a look that gives up still marks YouTube's copy for the upgrade however late
        // YouTube was ready.
        let holdCap = ahead ? self.aheadSourceWait : self.directSourceWait
        let sourcesTimeout = ahead ? self.aheadSourceWait + (self.substituteTimeout - self.directSourceWait) : self.substituteTimeout
        // The sources' lookup runs outside the race, so a YouTube win can hand it, still running, to
        // the second look (Android `DirectSourceGate.startedOnYouTube`) instead of cancelling it.
        // Their limit still bounds it. Every other way out of the race cancels it.
        let lookup = Task<ResolvedStream?, Never> {
            let found = try? await self.withTimeout(sourcesTimeout, {
                try await self.substituteForYouTube(target, request: request)
            })
            return found ?? nil
        }
        var handedOff = false
        defer { if !handedOff { lookup.cancel() } }
        return try await withThrowingTaskGroup(of: Leg.self) { group in
            group.addTask {
                let found = await Self.answer(of: lookup)
                try Task.checkCancellation()
                return .substitute(found)
            }
            group.addTask {
                do { return .youTube(.success(try await resolver.resolveStream(for: song, request: request))) }
                catch { return .youTube(.failure(error)) }
            }
            defer { group.cancelAll() }
            var youTubeResult: Result<ResolvedStream, Error>?
            var substituteDone = false
            var held: ResolvedStream?
            while let leg = try await group.next() {
                switch leg {
                case .substitute(let stream?):
                    note("a ranked source won with \(stream.format.summary)")
                    return stream
                case .substitute(nil):
                    substituteDone = true
                    note("no ranked source had it" + (youTubeResult == nil ? "; waiting on YouTube" : ""))
                    if let youTubeResult { return try youTubeResult.get() }
                    if let held {
                        note("releasing YouTube's held stream")
                        return held
                    }
                case .youTube(.success(var stream)):
                    if request.waitsForSources, !substituteDone {
                        held = stream
                        note("YouTube ready with \(stream.format.summary); holding it for the ranked sources")
                        let spent = started.duration(to: .now)
                        let hold = ahead ? max(0, holdCap - Double(spent.components.seconds) - Double(spent.components.attoseconds) / 1e18) : holdCap
                        group.addTask {
                            try await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
                            return .waitedLongEnough
                        }
                        continue
                    }
                    // The sources are still looking: sound now, quality shortly after.
                    if !substituteDone {
                        stream.belowRequest = true
                        handOff(lookup, for: song.videoId)
                        handedOff = true
                    }
                    note("YouTube won with \(stream.format.summary)" + (substituteDone ? "" : "; ranked sources still looking, handed to the second look"))
                    return stream
                case .youTube(let failure):
                    // A YouTube walk that ended without a URL has not won anything: an age-gated
                    // track YouTube will never serve may be one a catalogue has.
                    youTubeResult = failure
                    note("YouTube failed" + (substituteDone ? "" : "; waiting on the ranked sources"))
                    if substituteDone { return try failure.get() }
                case .waitedLongEnough:
                    guard var stream = held else { continue }
                    stream.belowRequest = true
                    handOff(lookup, for: song.videoId)
                    handedOff = true
                    note("no ranked source in time; YouTube plays and the upgrade carries on with their lookup")
                    return stream
                }
            }
            if let youTubeResult { return try youTubeResult.get() }
            throw SourceResolutionError.noSource(song.title)
        }
    }

    /// The ranked sources' lookup for `videoId` that was still running when YouTube won its race,
    /// handed over once (Android `DirectSourceGate.stillLooking`): whoever takes it owns it, and
    /// cancels it if it no longer wants the answer. Nil once it has finished untaken.
    public func takeStillLooking(_ videoId: String) -> Task<ResolvedStream?, Never>? {
        lookupsLock.withLock { stillLooking.removeValue(forKey: videoId) }
    }

    /// Cancels and drops any in-flight substitute lookups that lost to YouTube (for example, when
    /// enabled sources change or all higher-ranked sources are disabled).
    public func clearStillLooking() {
        let running = lookupsLock.withLock { () -> [Task<ResolvedStream?, Never>] in
            let tasks = Array(stillLooking.values)
            stillLooking.removeAll()
            return tasks
        }
        for task in running { task.cancel() }
    }

    private func handOff(_ lookup: Task<ResolvedStream?, Never>, for videoId: String) {
        lookupsLock.withLock { stillLooking[videoId] = lookup }
        // Kept only while it runs, as Android's is: one nobody took finishes into the sources'
        // caches, where a later search finds its answer.
        Task { [weak self] in
            _ = await lookup.value
            guard let self else { return }
            self.lookupsLock.withLock {
                if self.stillLooking[videoId] == lookup { self.stillLooking[videoId] = nil }
            }
        }
    }

    /// `lookup`'s answer, or nil as soon as the caller is cancelled: the wait is let go of, the
    /// lookup isn't.
    private static func answer(of lookup: Task<ResolvedStream?, Never>) async -> ResolvedStream? {
        // Boxed: the gate keeps an early value in an optional, where a bare nil would read as none.
        struct Answer: Sendable { var stream: ResolvedStream? }
        if Task.isCancelled { return nil }
        let gate = ResumeOnce<Answer>()
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Answer, Never>) in
                gate.install(continuation)
                Task { gate.resume(with: Answer(stream: await lookup.value)) }
            }
        } onCancel: {
            gate.resume(with: Answer(stream: nil))
        }
        return answer.stream
    }

    // MARK: Entry points (Android's)

    /// A `bitchord://source?s=…&t=…&n=…` URI (``SourceRegistry/trackURI(configId:trackId:)`` or
    /// PlaybackPolicy's `PlaybackURI.source`), resolved; nil when nothing enabled could serve it.
    public func resolve(uri: String, request: StreamRequest) async throws -> ResolvedStream? {
        guard let components = URLComponents(string: uri),
              let configId = components.queryItems?.first(where: { $0.name == "s" })?.value,
              let trackId = components.queryItems?.first(where: { $0.name == "t" })?.value else { return nil }
        return try await resolve(configId: configId, trackId: trackId, target: Self.target(in: uri), request: request)
    }

    /// The recording a playback URI describes (`n` title, `a` artist, `d` seconds, `l` album,
    /// `e` explicit, `m` music video), for matching it elsewhere.
    public static func target(in uri: String) -> TrackMatcher.Target {
        let items = URLComponents(string: uri)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        return TrackMatcher.Target(
            value("n") ?? "",
            value("a") ?? "",
            durationSec: value("d").flatMap { Int($0) },
            album: value("l"),
            isExplicit: value("e").map { $0 == "1" },
            isVideo: value("m") == "1"
        )
    }

    /// A source-backed track: the pinned source, stepped over when it fails, with a lossless
    /// upgrade from a higher-ranked source first when lossless is asked for and the pin can't.
    public func resolve(configId: String, trackId: String, target: TrackMatcher.Target, request: StreamRequest) async throws -> ResolvedStream? {
        let tier = request.tier
        // Downloads aren't budgeted by the connection's ceiling (see forDownload), though a fallback
        // ask can restrict `permittedSources` to `[.youtube]` to skip a failing source.
        let isDownload = request.purpose == .download
        let active = isDownload
            ? registry.active().filter { request.permits($0.kind) && $0.allowsDownloads }
            : registry.activeForPlayback(request)
        // A pin identifies where the row came from; it does not override the source switch. Looking
        // the instance up directly reopened disabled sources' tracks already in the queue.
        let pinned = active.first { $0.configId == configId }

        if tier == .lossless, pinned?.kind.canServeLossless != true {
            var bestUpgrade: (source: MusicSource, stream: ResolvedStream)?
            for source in Self.rankedAbove(configId, active) where source.kind.canServeLossless {
                guard let upgraded = try await matchAndStream(source, target, tier) else { continue }
                // Only a genuinely lossless answer beats the pin: a lossless-capable source that
                // settled for a transcode of this track has not beaten the listener's own source.
                guard upgraded.format.isLossless == true else { continue }
                if isDownload, !(await firstBytesArrive(upgraded)) {
                    SourcesLog.w("\(source.displayName)'s lossless upgrade URL for '\(target.title)' failed reachability check; skipping")
                    continue
                }
                if upgraded.format.isHiRes || upgraded.format.isDolbyAtmos {
                    SourcesLog.d("lossless upgrade: '\(target.title)' served by \(source.displayName)")
                    return upgraded
                }
                if bestUpgrade == nil || Self.isBetter(upgraded.format, than: bestUpgrade?.stream.format) {
                    bestUpgrade = (source, upgraded)
                }
            }
            if let (source, upgraded) = bestUpgrade {
                SourcesLog.d("lossless upgrade: '\(target.title)' served by \(source.displayName)")
                return upgraded
            }
        }

        if let pinned, var stream = try await attempt(pinned, { try await pinned.stream(trackId: trackId, tier: tier) }) {
            stream.sourceConfigId = pinned.configId
            if !isDownload { return stream }
            if await firstBytesArrive(stream) { return stream }
            SourcesLog.w("\(pinned.displayName)'s download URL for '\(target.title)' failed reachability check; falling back")
        }

        // Last resort: a track whose own source is down is still a track the user asked for.
        guard let (source, stream) = try await bestAcross(
            active.filter { $0.configId != configId },
            target,
            tier,
            provesFirstBytes: isDownload
        ) else {
            return nil
        }
        SourcesLog.d("fallback: '\(target.title)' served by \(source.displayName)")
        return stream
    }

    /// The stream for a YouTube track from a source ranked above YouTube, or nil. Every ranked
    /// source is asked at once and the first playable answer taken — this is the latency-critical
    /// half, racing YouTube's own walk; ``upgradeFor(_:playing:servedBy:request:)`` is where a slow
    /// source's better answer gets its hearing.
    public func substituteForYouTube(_ target: TrackMatcher.Target, request: StreamRequest) async throws -> ResolvedStream? {
        // Video rows keep YouTube's own stream: a catalogue match is another recording and can be a
        // wrong song altogether.
        guard target.title.nonBlank != nil, !target.isVideo else { return nil }
        if request.tier == .lossless, !AudioRouteLosslessGate.allowsLosslessForCurrentRoute {
            LosslessUpgradeDiagnostics.shared.begin(videoId: target.videoId)
            LosslessUpgradeDiagnostics.shared.noteGeneral(videoId: target.videoId, .builtInSpeaker)
            SourcesLog.d("built-in speaker output: skipping lossless lookup & cache for '\(target.title)'")
            return nil
        }
        let active = registry.activeForPlayback(request)
        guard let youtube = active.first(where: { $0.kind == .youtube }) else { return nil }
        let atmos = await environment.atmosWanted()
        if request.tier == .lossless,
           let videoId = target.videoId?.nonBlank,
           SourceRegistry.parseTrackKey(videoId) == nil,
           let local = LosslessAudioFileCache.shared.localStream(for: videoId, atmosAllowed: atmos) {
            LosslessUpgradeDiagnostics.shared.begin(videoId: target.videoId)
            LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: "Local Cache")
            SourcesLog.i("lossless Layer-2 file cache HIT: '\(target.title)' (\(local.format.summary)) — 0ms, 0 API calls")
            return local
        }
        if let (source, manual) = await resolveManualMapping(for: target, active: active, request: request, provesFirstBytes: true) {
            SourcesLog.d("manual lossless mapping: '\(target.title)' served by \(source.displayName) over YouTube at \(manual.format.summary)")
            return manual
        }
        let askedSources = Self.rankedAbove(youtube.configId, active)
        // Passive bookkeeping for the Audio Pipeline sheet; nothing below depends on it.
        LosslessUpgradeDiagnostics.shared.begin(videoId: target.videoId)
        LosslessUpgradeDiagnostics.shared.noteScope(videoId: target.videoId, request: request, ranked: askedSources)

        if request.tier == .lossless, !askedSources.isEmpty {
            let activeIds = Set(askedSources.map(\.configId))
            let fingerprint = LosslessResolutionCache.sourceFingerprint(of: askedSources)
            switch LosslessResolutionCache.shared.lookup(target: target, activeConfigIds: activeIds, sourceFingerprint: fingerprint) {
            case .hit(let cached, let pluginName):
                if await firstBytesVerdict(cached, timeout: Self.firstBytesTimeout) == nil {
                    LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: pluginName)
                    SourcesLog.d("lossless cache hit: '\(target.title)' served by \(pluginName) at \(cached.format.summary)")
                    return cached
                }
                LosslessResolutionCache.shared.invalidate(for: target)
            case .noMatch(let pluginNames):
                for plugin in pluginNames {
                    LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: plugin, .noMatch)
                }
                SourcesLog.d("lossless negative cache hit (90s memory TTL): '\(target.title)' — skipping plugin API calls")
                return nil
            case .miss:
                break
            }

            // Layer-1 persistent match shortcut: skip /search + fuzzy matching and go straight to /stream/<externalTrackID>.
            if let (source, direct) = await resolvePersistentMatch(
                for: target,
                candidates: askedSources,
                playing: nil,
                provesFirstBytes: true,
                firstBytesTimeout: Self.firstBytesTimeout
            ) {
                LosslessResolutionCache.shared.storeHit(stream: direct, pluginName: source.displayName, for: target)
                return direct
            }

            let inFlightKey = "\(LosslessResolutionCache.normalizedKey(title: target.title, artist: target.artist, durationSec: target.durationSec))|\(fingerprint)"
            let answer = try await LosslessResolutionCache.shared.coalesce(key: inFlightKey) {
                let enriched = await self.enrichedTarget(target)
                guard let (source, stream) = try await self.concurrentLosslessAcross(
                    askedSources, enriched, request.tier,
                    provesFirstBytes: true,
                    firstBytesTimeout: Self.firstBytesTimeout,
                    perSourceTimeout: Self.perSourceStartRaceTimeout
                ) else {
                    if Self.shouldNegativeCacheMiss(videoId: target.videoId, askedSources: askedSources) {
                        LosslessResolutionCache.shared.storeNoMatch(
                            for: target,
                            sourceFingerprint: fingerprint,
                            pluginNames: askedSources.map(\.displayName)
                        )
                    }
                    return LosslessResolutionCache.CoalescedAnswer()
                }
                if stream.format.isLossless == true || stream.format.isDolbyAtmos {
                    LosslessResolutionCache.shared.storeHit(stream: stream, pluginName: source.displayName, for: target)
                }
                return LosslessResolutionCache.CoalescedAnswer(sourceDisplayName: source.displayName, stream: stream)
            }
            guard let stream = answer.stream else { return nil }
            SourcesLog.d("substituted: '\(target.title)' served by \(answer.sourceDisplayName ?? "source") over YouTube at \(stream.format.summary)"
                + (stream.belowRequest ? " (below request)" : ""))
            return stream
        }

        let enriched = await enrichedTarget(target)
        guard let (source, stream) = try await bestAcross(askedSources, enriched, request.tier, provesFirstBytes: true) else {
            return nil
        }
        SourcesLog.d("substituted: '\(target.title)' served by \(source.displayName) over YouTube at \(stream.format.summary)"
            + (stream.belowRequest ? " (below request)" : ""))
        return stream
    }

    /// The reliable last rung for a source-backed item whose stream failed in the player: YouTube
    /// only (the failed source must not return the same URL), found by metadata, strictly.
    public func youtubeFallback(_ target: TrackMatcher.Target) async throws -> ResolvedStream? {
        guard target.title.nonBlank != nil, !target.isVideo else { return nil }
        guard let youtube = registry.active().first(where: { $0.kind == .youtube }) else { return nil }
        let stream = try await matchAndStream(
            youtube, target, .best,
            strictLength: target.durationSec != nil,
            requireSharedArtist: true
        )
        if stream != nil { SourcesLog.d("YouTube fallback matched '\(target.title)' after its higher-quality source failed") }
        return stream
    }

    /// Background queue prefetch for non-YouTube sources is intentionally disabled to conserve
    /// external plugin API quota (only the currently playing track queries lossless sources).
    public func prefetchSubstitute(_ target: TrackMatcher.Target, request: StreamRequest) async throws -> ResolvedStream? {
        return nil
    }

    /// A stream that genuinely beats what is playing, for a track already playing — or nil.
    ///
    /// Every ranked source is asked at once, patiently (`waitForAll`), including lossy ones: the
    /// bar is ``worthSwapping(_:playing:)``, not "satisfies the request", and a 320 kbps AAC clears
    /// it over YouTube's AAC. `target` must carry the runtime of the track actually playing: length
    /// is the check a title can't fake. `servedBy` is left out (asking it again only reproduces the
    /// stream playing). A copy whose server won't send it (a 502, a dead link) is passed over for
    /// the next source's, rather than chosen and then dropped by the upgrade's own warm-up.
    public func upgradeFor(
        _ target: TrackMatcher.Target,
        playing: StreamFormat?,
        servedBy: String? = nil,
        request: StreamRequest
    ) async throws -> ResolvedStream? {
        guard target.title.nonBlank != nil, target.durationSec != nil, !target.isVideo else { return nil }
        if request.tier == .lossless, !AudioRouteLosslessGate.allowsLosslessForCurrentRoute {
            LosslessUpgradeDiagnostics.shared.noteGeneral(videoId: target.videoId, .builtInSpeaker)
            SourcesLog.d("built-in speaker output: skipping lossless upgrade for '\(target.title)'")
            return nil
        }
        let active = registry.activeForPlayback(request)
        guard let youtube = active.first(where: { $0.kind == .youtube }) else { return nil }
        let atmos = await environment.atmosWanted()
        if request.tier == .lossless,
           let videoId = target.videoId?.nonBlank,
           SourceRegistry.parseTrackKey(videoId) == nil,
           let local = LosslessAudioFileCache.shared.localStream(for: videoId, atmosAllowed: atmos),
           Self.worthSwapping(local.format, playing: playing) {
            LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: "Local Cache")
            SourcesLog.i("lossless Layer-2 file cache HIT (upgrade): '\(target.title)' (\(local.format.summary)) — 0ms, 0 API calls")
            return local
        }
        if let (source, manual) = await resolveManualMapping(for: target, active: active, request: request, provesFirstBytes: true) {
            SourcesLog.d("manual lossless upgrade: '\(target.title)' served by \(source.displayName) at \(manual.format.summary)")
            return manual
        }
        let candidates = Self.rankedAbove(youtube.configId, active).filter { $0.configId != servedBy }
        LosslessUpgradeDiagnostics.shared.noteScope(videoId: target.videoId, request: request, ranked: candidates)
        let upgradeWantsLossless = request.tier == .lossless

        if upgradeWantsLossless, !candidates.isEmpty {
            let activeIds = Set(candidates.map(\.configId))
            let fingerprint = LosslessResolutionCache.sourceFingerprint(of: candidates)
            switch LosslessResolutionCache.shared.lookup(target: target, activeConfigIds: activeIds, sourceFingerprint: fingerprint) {
            case .hit(let cached, let pluginName):
                if !Self.worthSwapping(cached.format, playing: playing) {
                    LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: pluginName, .notBetter(cached.format.summary))
                    return nil
                }
                if await firstBytesVerdict(cached, timeout: Self.upgradeFirstBytesTimeout) == nil {
                    LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: pluginName)
                    SourcesLog.d("lossless cache hit (upgrade): '\(target.title)' at \(cached.format.summary) from \(pluginName)")
                    return cached
                }
                LosslessResolutionCache.shared.invalidate(for: target)
            case .noMatch(let pluginNames):
                for plugin in pluginNames {
                    LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: plugin, .noMatch)
                }
                SourcesLog.d("lossless negative cache hit (upgrade, 90s memory TTL): '\(target.title)' — skipping plugin API calls")
                return nil
            case .miss:
                break
            }

            // Layer-1 persistent match shortcut: skip /search + fuzzy matching and go straight to /stream/<externalTrackID>.
            if let (source, direct) = await resolvePersistentMatch(
                for: target,
                candidates: candidates,
                playing: playing,
                provesFirstBytes: true,
                firstBytesTimeout: Self.upgradeFirstBytesTimeout
            ) {
                LosslessResolutionCache.shared.storeHit(stream: direct, pluginName: source.displayName, for: target)
                return direct
            }

            let inFlightKey = "\(LosslessResolutionCache.normalizedKey(title: target.title, artist: target.artist, durationSec: target.durationSec))|\(fingerprint)"
            let answer = try await LosslessResolutionCache.shared.coalesce(key: inFlightKey) {
                let enriched = await self.enrichedTarget(target)
                guard let (source, chosen) = try await self.concurrentLosslessAcross(
                    candidates, enriched, request.tier,
                    waitForAll: true, strictLength: true, requireSharedArtist: true, provesFirstBytes: true,
                    firstBytesTimeout: Self.upgradeFirstBytesTimeout,
                    perSourceTimeout: Self.perSourceUpgradeRaceTimeout,
                    accept: { candidate, stream in
                        let worth = Self.worthSwapping(stream.format, playing: playing)
                        if !worth {
                            LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: candidate.displayName,
                                                                     .notBetter(stream.format.summary))
                            SourcesLog.d("\(candidate.displayName)'s \(stream.format.summary) isn't worth swapping "
                                + "'\(target.title)' off \(playing?.summary ?? "an unmeasured stream")")
                        }
                        return worth
                    }
                ) else {
                    if Self.shouldNegativeCacheMiss(videoId: target.videoId, askedSources: candidates) {
                        LosslessResolutionCache.shared.storeNoMatch(
                            for: target,
                            sourceFingerprint: fingerprint,
                            pluginNames: candidates.map(\.displayName)
                        )
                    }
                    return LosslessResolutionCache.CoalescedAnswer()
                }
                if chosen.format.isLossless == true || chosen.format.isDolbyAtmos {
                    LosslessResolutionCache.shared.storeHit(stream: chosen, pluginName: source.displayName, for: target)
                }
                return LosslessResolutionCache.CoalescedAnswer(sourceDisplayName: source.displayName, stream: chosen)
            }
            guard let chosen = answer.stream else { return nil }
            SourcesLog.d("upgrade found: '\(target.title)' at \(chosen.format.summary) from \(answer.sourceDisplayName ?? "source")")
            return chosen
        }

        let enriched = await enrichedTarget(target)
        guard let (source, chosen) = try await bestAcross(
            candidates, enriched, request.tier,
            waitForAll: true, strictLength: true, requireSharedArtist: true, provesFirstBytes: true,
            patience: Self.upgradePatience, firstBytesTimeout: Self.upgradeFirstBytesTimeout,
            accept: { candidate, stream in
                let worth = Self.worthSwapping(stream.format, playing: playing)
                if !worth {
                    if upgradeWantsLossless {
                        LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: candidate.displayName,
                                                                 .notBetter(stream.format.summary))
                    }
                    // Named rather than skipped silently: a silent skip reads like a source having
                    // nothing.
                    SourcesLog.d("\(candidate.displayName)'s \(stream.format.summary) isn't worth swapping "
                        + "'\(target.title)' off \(playing?.summary ?? "an unmeasured stream")")
                }
                return worth
            }
        ) else { return nil }
        SourcesLog.d("upgrade found: '\(target.title)' at \(chosen.format.summary) from \(source.displayName)")
        return chosen
    }

    /// Resolves a lossless stream using a two-tier priority strategy:
    /// 1. **Primary (#1 ranked, e.g. Muzo Data) deep dig**: queries the top-ranked enabled source
    ///    first, stays on it to retry with a cleaned normalized title (`TrackMatcher.cleanedRetryTarget`)
    ///    when raw metadata misses, and performs one short-delayed retry (`0.7 s`) on cold-start
    ///    transient network errors/timeouts before ever moving to secondary sources.
    /// 2. **Secondary (#2+) fast concurrent race with circuit breaker**: only queried once #1 truly
    ///    has no match or failed after retry; each secondary source is capped at a tight `2.8 s`
    ///    timeout and trips a 15-minute circuit-breaker cooldown after 2 consecutive failures/timeouts/
    ///    empty misses (or immediately on `SESSION EXPIRED` / HTTP 401/403).
    private func concurrentLosslessAcross(
        _ sources: [MusicSource],
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        waitForAll: Bool = false,
        strictLength: Bool = false,
        requireSharedArtist: Bool = false,
        provesFirstBytes: Bool = false,
        firstBytesTimeout: TimeInterval = SourceResolver.firstBytesTimeout,
        perSourceTimeout: TimeInterval = SourceResolver.perSourceUpgradeRaceTimeout,
        accept: @escaping @Sendable (MusicSource, ResolvedStream) -> Bool = { _, _ in true }
    ) async throws -> (MusicSource, ResolvedStream)? {
        guard !sources.isEmpty else { return nil }
        let atmos = await environment.atmosWanted()
        let losslessOrdered = sources.filter { $0.kind.canServeLossless }
        let otherSources = sources.filter { !$0.kind.canServeLossless }

        if let primarySource = losslessOrdered.first {
            let enabledIds = losslessOrdered.map(\.configId)
            _ = await SourceWarmupManager.shared.awaitFirstReadyIfCold(enabledConfigIds: enabledIds, timeout: 4.0)
            try Task.checkCancellation()

            // Tier 1: Deep-dig the #1 ranked enabled lossless source (clean-title retry inside
            // `matchAndStream` + one 0.7 s delayed retry on cold-start transient errors/timeouts).
            if !SourceWarmupManager.shared.isSessionExpiredOrRejected(primarySource.configId) {
                if let winner = try await probePrimarySourceWithDeepDig(
                    primarySource,
                    target: target,
                    tier: tier,
                    waitForAll: waitForAll,
                    strictLength: strictLength,
                    requireSharedArtist: requireSharedArtist,
                    provesFirstBytes: provesFirstBytes,
                    firstBytesTimeout: firstBytesTimeout,
                    perSourceTimeout: perSourceTimeout,
                    atmos: atmos,
                    accept: accept
                ) {
                    return winner
                }
            } else {
                SourcesLog.d("lossless upgrade '\(target.title)': skipping #1 \(primarySource.displayName) (SESSION EXPIRED/rejected this launch)")
            }

            // Tier 2: Secondary (#2+) enabled lossless sources — skip circuit-open/expired ones
            // and race remaining ones with a tight 2.8 s cap.
            let secondaryRaw = Array(losslessOrdered.dropFirst())
            if !secondaryRaw.isEmpty {
                var activeSecondaries: [MusicSource] = []
                for sec in secondaryRaw {
                    if SourceWarmupManager.shared.isCircuitOpenOrExpired(sec.configId) {
                        SourcesLog.d("lossless upgrade '\(target.title)': skipping secondary \(sec.displayName) (15m circuit-breaker cooldown / expired)")
                    } else {
                        activeSecondaries.append(sec)
                    }
                }
                if !activeSecondaries.isEmpty {
                    let secondaryTimeout = Self.secondarySourceTimeout
                    if let winner = try await raceLosslessGroup(
                        activeSecondaries,
                        target: target,
                        tier: tier,
                        waitForAll: waitForAll,
                        strictLength: strictLength,
                        requireSharedArtist: requireSharedArtist,
                        provesFirstBytes: provesFirstBytes,
                        firstBytesTimeout: min(firstBytesTimeout, secondaryTimeout),
                        perSourceTimeout: secondaryTimeout,
                        atmos: atmos,
                        isSecondaryGroup: true,
                        accept: accept
                    ) {
                        return winner
                    }
                }
            }
        }

        if !otherSources.isEmpty {
            return try await bestAcross(
                otherSources, target, tier,
                waitForAll: waitForAll, strictLength: strictLength,
                requireSharedArtist: requireSharedArtist, provesFirstBytes: provesFirstBytes,
                firstBytesTimeout: firstBytesTimeout, accept: accept
            )
        }
        return nil
    }

    /// Deep-digs the #1 ranked lossless source:
    /// - Runs `matchAndStream` (which tries raw/canonical queries AND stays on #1 to retry with
    ///   `TrackMatcher.cleanedRetryTarget` when raw queries miss cleanly).
    /// - If #1 encounters a cold-start network glitch / timeout / 5xx transient error, waits `0.7 s`,
    ///   clears stale completed track calls on #1, and retries #1 once before giving up to #2+.
    private func probePrimarySourceWithDeepDig(
        _ source: MusicSource,
        target: TrackMatcher.Target,
        tier: StreamRequest.Tier,
        waitForAll: Bool,
        strictLength: Bool,
        requireSharedArtist: Bool,
        provesFirstBytes: Bool,
        firstBytesTimeout: TimeInterval,
        perSourceTimeout: TimeInterval,
        atmos: Bool,
        accept: @escaping @Sendable (MusicSource, ResolvedStream) -> Bool
    ) async throws -> (MusicSource, ResolvedStream)? {
        let probeCap = min(firstBytesTimeout, 8.0)

        for attemptIndex in 0..<2 {
            try Task.checkCancellation()
            let asked = ContinuousClock.now
            let attemptTimeout = attemptIndex == 0 ? perSourceTimeout : min(perSourceTimeout, 6.5)
            var shouldRetryTransient = false

            do {
                let fetched: ResolvedStream?? = try await self.withTimeout(attemptTimeout) {
                    try await self.matchAndStream(
                        source, target, tier,
                        waitForAll: waitForAll,
                        strictLength: strictLength,
                        requireSharedArtist: requireSharedArtist,
                        atmosWanted: atmos
                    )
                }
                let elapsedMs = Int(TrackLog.ms(since: asked))
                guard let unwrapped = fetched else {
                    let msg = "timed out after \(Int(attemptTimeout))s"
                    LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: source.displayName, .timeout)
                    SourcesLog.w("lossless #1 '\(target.title)': \(source.displayName) \(msg) (attempt \(attemptIndex + 1))")
                    shouldRetryTransient = true
                    if attemptIndex == 1 {
                        SourceWarmupManager.shared.recordFailure(
                            configId: source.configId,
                            displayName: source.displayName,
                            reason: msg,
                            isSessionExpiredOrAuth: false
                        )
                    }
                    if !shouldRetryTransient || attemptIndex == 1 { return nil }
                    try await Task.sleep(nanoseconds: UInt64(Self.primaryTransientRetryDelay * 1_000_000_000))
                    await source.clearAllTrackCalls()
                    continue
                }

                guard let found = unwrapped else {
                    let lastReason = LosslessUpgradeDiagnostics.shared.attempt(for: target.videoId)?
                        .outcomes.last(where: { $0.plugin == source.displayName })?.reason
                    if let lastReason {
                        let transient = Self.isTransientDiagnosticReason(lastReason)
                        if transient && attemptIndex == 0 {
                            SourcesLog.w("lossless #1 '\(target.title)': \(source.displayName) transient error (\(lastReason)) in \(elapsedMs)ms — retrying in \(Int(Self.primaryTransientRetryDelay * 1000))ms")
                            try await Task.sleep(nanoseconds: UInt64(Self.primaryTransientRetryDelay * 1_000_000_000))
                            await source.clearAllTrackCalls()
                            continue
                        }
                        Self.recordDiagnosticHealth(source: source, reason: lastReason)
                    }
                    SourcesLog.d("lossless #1 '\(target.title)': \(source.displayName) confirmed no match in \(elapsedMs)ms")
                    return nil
                }

                guard accept(source, found) else { return nil }

                if provesFirstBytes {
                    let verdict = await self.firstBytesVerdict(found, timeout: probeCap)
                    try Task.checkCancellation()
                    if let verdict {
                        if Self.isTransientDiagnosticReason(verdict) && attemptIndex == 0 {
                            SourcesLog.w("lossless #1 '\(target.title)': \(source.displayName) reachability transient (\(verdict)) — retrying once")
                            try await Task.sleep(nanoseconds: UInt64(Self.primaryTransientRetryDelay * 1_000_000_000))
                            await source.clearAllTrackCalls()
                            continue
                        }
                        LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: source.displayName, verdict)
                        Self.recordDiagnosticHealth(source: source, reason: verdict)
                        SourcesLog.w("lossless #1 '\(target.title)': \(source.displayName) failed reachability (\(verdict)) in \(TrackLog.ms(since: asked))ms")
                        return nil
                    }
                }

                let totalMs = Int(TrackLog.ms(since: asked))
                SourceWarmupManager.shared.recordSuccess(
                    configId: source.configId,
                    displayName: source.displayName,
                    baseUrl: source.config?.baseUrl ?? "",
                    detail: nil,
                    latencyMs: totalMs,
                    supportsLossless: found.format.isLossless == true || found.format.isDolbyAtmos,
                    supportsHiRes: found.format.isHiRes
                )
                LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: source.displayName)
                SourcesLog.i("lossless #1 '\(target.title)': WINNER \(source.displayName) (\(found.format.summary)) in \(totalMs)ms (attempt \(attemptIndex + 1))")
                return (source, found)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let elapsedMs = Int(TrackLog.ms(since: asked))
                let desc = error.localizedDescription
                let isAuthOrExpired = SourceWarmupManager.isSessionExpiredMessage(desc)
                    || { if case AddonError.rejected = error { return true }; return false }()
                if isAuthOrExpired || attemptIndex == 1 {
                    SourceWarmupManager.shared.recordFailure(
                        configId: source.configId,
                        displayName: source.displayName,
                        reason: desc,
                        isSessionExpiredOrAuth: isAuthOrExpired
                    )
                    SourcesLog.w("lossless #1 '\(target.title)': \(source.displayName) failed in \(elapsedMs)ms — \(desc)")
                    return nil
                }
                SourcesLog.w("lossless #1 '\(target.title)': \(source.displayName) transient failure (\(desc)) — retrying in \(Int(Self.primaryTransientRetryDelay * 1000))ms")
                try await Task.sleep(nanoseconds: UInt64(Self.primaryTransientRetryDelay * 1_000_000_000))
                await source.clearAllTrackCalls()
            }
        }
        return nil
    }

    private static func isTransientDiagnosticReason(_ reason: LosslessUpgradeDiagnostics.Reason) -> Bool {
        switch reason {
        case .timeout, .noAudio:
            return true
        case .http(let code) where code >= 500 || code == 408:
            return true
        case .error(let detail):
            if SourceWarmupManager.isSessionExpiredMessage(detail) { return false }
            let low = detail.lowercased()
            return low.contains("timed out")
                || low.contains("connection")
                || low.contains("network")
                || low.contains("offline")
                || low.contains("reset")
                || low.contains("could not connect")
        default:
            return false
        }
    }

    private func raceLosslessGroup(
        _ sources: [MusicSource],
        target: TrackMatcher.Target,
        tier: StreamRequest.Tier,
        waitForAll: Bool,
        strictLength: Bool,
        requireSharedArtist: Bool,
        provesFirstBytes: Bool,
        firstBytesTimeout: TimeInterval,
        perSourceTimeout: TimeInterval,
        atmos: Bool,
        isSecondaryGroup: Bool = false,
        accept: @escaping @Sendable (MusicSource, ResolvedStream) -> Bool
    ) async throws -> (MusicSource, ResolvedStream)? {
        guard !sources.isEmpty else { return nil }
        enum RaceEvent: Sendable {
            case finished(rank: Int, stream: ResolvedStream?, elapsedMs: Int)
            case graceElapsed
        }
        let raceStarted = ContinuousClock.now
        let probeCap = isSecondaryGroup ? min(firstBytesTimeout, perSourceTimeout) : min(firstBytesTimeout, 8.0)

        return try await withThrowingTaskGroup(of: RaceEvent.self) { group in
            for (rank, source) in sources.enumerated() {
                group.addTask(priority: .userInitiated) {
                    let asked = ContinuousClock.now
                    do {
                        let fetched: ResolvedStream?? = try await self.withTimeout(perSourceTimeout) {
                            try await self.matchAndStream(
                                source, target, tier,
                                waitForAll: waitForAll,
                                strictLength: strictLength,
                                requireSharedArtist: requireSharedArtist,
                                atmosWanted: atmos
                            )
                        }
                        let elapsedMs = Int(TrackLog.ms(since: asked))
                        guard let unwrapped = fetched else {
                            let msg = "timed out after \(String(format: "%.1f", perSourceTimeout))s"
                            if isSecondaryGroup {
                                SourceWarmupManager.shared.recordSecondaryMissOrFailure(
                                    configId: source.configId,
                                    displayName: source.displayName,
                                    reason: msg,
                                    isSessionExpiredOrAuth: false
                                )
                            } else {
                                SourceWarmupManager.shared.recordFailure(
                                    configId: source.configId,
                                    displayName: source.displayName,
                                    reason: msg,
                                    isSessionExpiredOrAuth: false
                                )
                            }
                            LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: source.displayName, .timeout)
                            SourcesLog.w("lossless race '\(target.title)': \(source.displayName) \(msg)")
                            return .finished(rank: rank, stream: nil, elapsedMs: elapsedMs)
                        }
                        guard let found = unwrapped else {
                            let lastReason = LosslessUpgradeDiagnostics.shared.attempt(for: target.videoId)?
                                .outcomes.last(where: { $0.plugin == source.displayName })?.reason
                            if isSecondaryGroup {
                                let (reasonText, isExpired) = Self.secondaryReasonSummary(lastReason)
                                SourceWarmupManager.shared.recordSecondaryMissOrFailure(
                                    configId: source.configId,
                                    displayName: source.displayName,
                                    reason: reasonText,
                                    isSessionExpiredOrAuth: isExpired
                                )
                            } else if let lastReason {
                                Self.recordDiagnosticHealth(source: source, reason: lastReason)
                            }
                            SourcesLog.d("lossless race '\(target.title)': \(source.displayName) missed in \(elapsedMs)ms")
                            return .finished(rank: rank, stream: nil, elapsedMs: elapsedMs)
                        }
                        guard accept(source, found) else {
                            return .finished(rank: rank, stream: nil, elapsedMs: elapsedMs)
                        }
                        if provesFirstBytes {
                            let verdict = await self.firstBytesVerdict(found, timeout: probeCap)
                            try Task.checkCancellation()
                            if let verdict {
                                LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: source.displayName, verdict)
                                if isSecondaryGroup {
                                    let (reasonText, isExpired) = Self.secondaryReasonSummary(verdict)
                                    SourceWarmupManager.shared.recordSecondaryMissOrFailure(
                                        configId: source.configId,
                                        displayName: source.displayName,
                                        reason: reasonText,
                                        isSessionExpiredOrAuth: isExpired
                                    )
                                } else {
                                    Self.recordDiagnosticHealth(source: source, reason: verdict)
                                }
                                SourcesLog.w("lossless race '\(target.title)': \(source.displayName) failed reachability (\(verdict)) in \(TrackLog.ms(since: asked))ms")
                                return .finished(rank: rank, stream: nil, elapsedMs: Int(TrackLog.ms(since: asked)))
                            }
                        }
                        let totalSourceMs = Int(TrackLog.ms(since: asked))
                        SourceWarmupManager.shared.recordSuccess(
                            configId: source.configId,
                            displayName: source.displayName,
                            baseUrl: source.config?.baseUrl ?? "",
                            detail: nil,
                            latencyMs: totalSourceMs,
                            supportsLossless: found.format.isLossless == true || found.format.isDolbyAtmos,
                            supportsHiRes: found.format.isHiRes
                        )
                        LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: source.displayName)
                        SourcesLog.i("lossless race '\(target.title)': \(source.displayName) (#\(rank + 1)) ready with \(found.format.summary) in \(totalSourceMs)ms")
                        return .finished(rank: rank, stream: found, elapsedMs: totalSourceMs)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        let elapsedMs = Int(TrackLog.ms(since: asked))
                        let desc = error.localizedDescription
                        let isAuthOrExpired = SourceWarmupManager.isSessionExpiredMessage(desc)
                            || { if case AddonError.rejected = error { return true }; return false }()
                        if isSecondaryGroup {
                            SourceWarmupManager.shared.recordSecondaryMissOrFailure(
                                configId: source.configId,
                                displayName: source.displayName,
                                reason: desc,
                                isSessionExpiredOrAuth: isAuthOrExpired
                            )
                        } else {
                            SourceWarmupManager.shared.recordFailure(
                                configId: source.configId,
                                displayName: source.displayName,
                                reason: desc,
                                isSessionExpiredOrAuth: isAuthOrExpired
                            )
                        }
                        SourcesLog.w("lossless race '\(target.title)': \(source.displayName) failed in \(elapsedMs)ms — \(desc)")
                        return .finished(rank: rank, stream: nil, elapsedMs: elapsedMs)
                    }
                }
            }
            defer { group.cancelAll() }

            var pendingRanks = Set(0..<sources.count)
            var best: (rank: Int, stream: ResolvedStream)?
            var graceScheduled = false

            while let event = try await group.next() {
                switch event {
                case .graceElapsed:
                    if let winner = best {
                        let chosen = sources[winner.rank]
                        SourcesLog.i("lossless race '\(target.title)': adopting \(chosen.displayName) (\(winner.stream.format.summary)) after preference grace in \(TrackLog.ms(since: raceStarted))ms")
                        return (chosen, winner.stream)
                    }
                case .finished(let rank, let stream, _):
                    pendingRanks.remove(rank)
                    if let stream {
                        let isBetterThanCurrent: Bool
                        if let current = best {
                            if Self.isBetter(stream.format, than: current.stream.format) {
                                isBetterThanCurrent = true
                            } else if !Self.isBetter(current.stream.format, than: stream.format) && rank < current.rank {
                                isBetterThanCurrent = true
                            } else {
                                isBetterThanCurrent = false
                            }
                        } else {
                            isBetterThanCurrent = true
                        }
                        if isBetterThanCurrent {
                            best = (rank, stream)
                        }
                    }

                    if let winner = best {
                        let higherStillRunning = pendingRanks.contains { $0 < winner.rank }
                        // Top-ranked source won, OR no higher-ranked healthy source is still running:
                        // return immediately and cancel remaining slower tasks.
                        if !higherStillRunning {
                            let chosen = sources[winner.rank]
                            SourcesLog.i("lossless race '\(target.title)': WINNER \(chosen.displayName) (\(winner.stream.format.summary)) in \(TrackLog.ms(since: raceStarted))ms")
                            return (chosen, winner.stream)
                        }
                        // A lower-ranked source answered first: give higher-ranked source(s) a brief
                        // 1.2 s preference grace window before upgrading with the fast responder.
                        if !graceScheduled {
                            graceScheduled = true
                            let grace = Self.preferenceGraceWindow
                            group.addTask {
                                try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
                                return .graceElapsed
                            }
                        }
                    }

                    if pendingRanks.isEmpty {
                        return best.map { (sources[$0.rank], $0.stream) }
                    }
                }
            }
            return best.map { (sources[$0.rank], $0.stream) }
        }
    }

    private static func secondaryReasonSummary(_ reason: LosslessUpgradeDiagnostics.Reason?) -> (String, Bool) {
        guard let reason else { return ("empty result", false) }
        switch reason {
        case .timeout:
            return ("timed out", false)
        case .http(let code) where code == 401 || code == 403:
            return ("HTTP \(code)", true)
        case .http(let code):
            return ("HTTP \(code)", false)
        case .emptyStream:
            return ("empty stream", false)
        case .noAudio:
            return ("no audio", false)
        case .noMatch:
            return ("no match / empty result", false)
        case .error(let detail):
            return (detail, SourceWarmupManager.isSessionExpiredMessage(detail))
        default:
            return ("unavailable", false)
        }
    }

    private static func recordDiagnosticHealth(source: MusicSource, reason: LosslessUpgradeDiagnostics.Reason) {
        switch reason {
        case .timeout:
            SourceWarmupManager.shared.recordFailure(
                configId: source.configId,
                displayName: source.displayName,
                reason: "Request timed out",
                isSessionExpiredOrAuth: false
            )
        case .http(429):
            SourceWarmupManager.shared.recordFailure(
                configId: source.configId,
                displayName: source.displayName,
                reason: "HTTP 429 rate limited",
                isSessionExpiredOrAuth: false
            )
        case .http(let code) where code == 401 || code == 403:
            SourceWarmupManager.shared.recordFailure(
                configId: source.configId,
                displayName: source.displayName,
                reason: "HTTP \(code)",
                isSessionExpiredOrAuth: true
            )
        case .http(let code) where code >= 500:
            SourceWarmupManager.shared.recordFailure(
                configId: source.configId,
                displayName: source.displayName,
                reason: "HTTP \(code)",
                isSessionExpiredOrAuth: false
            )
        case .error(let detail):
            let expired = SourceWarmupManager.isSessionExpiredMessage(detail)
            if expired || detail.lowercased().contains("timed out") || detail.lowercased().contains("cannot connect") {
                SourceWarmupManager.shared.recordFailure(
                    configId: source.configId,
                    displayName: source.displayName,
                    reason: detail,
                    isSessionExpiredOrAuth: expired
                )
            }
        default:
            break
        }
    }

    /// True only when every lossless-capable source we asked answered cleanly with `.noMatch`
    /// (never on HTTP errors, rate limits, timeouts, empty streams, or cancellations).
    private static func shouldNegativeCacheMiss(videoId: String?, askedSources: [MusicSource]) -> Bool {
        let losslessSources = askedSources.filter { $0.kind.canServeLossless }
        guard !losslessSources.isEmpty,
              let attempt = LosslessUpgradeDiagnostics.shared.attempt(for: videoId),
              !attempt.outcomes.isEmpty else { return false }
        let byPlugin = Dictionary(attempt.outcomes.map { ($0.plugin, $0.reason) }, uniquingKeysWith: { _, latest in latest })
        return losslessSources.allSatisfy { source in
            byPlugin[source.displayName] == .noMatch
        }
    }

    /// The copy of a track about to be downloaded that is worth keeping over YouTube's, or nil.
    ///
    /// 1. **Bit-exact, in rank order** — on the lossless tier only. The first genuinely lossless
    ///    (or Dolby Atmos) file wins outright.
    /// 2. **The best lossy copy otherwise**, raced across everything else at once, weighed with
    ///    ``isBetter(_:than:)``. JioSaavn's 320 comes in here.
    /// 3. **YouTube**, by returning nil — also when the best lossy copy doesn't clear
    ///    ``beatsYouTubeAac(_:)``.
    ///
    /// The capped tier (Standard, 128 kbps) returns nil at once: a source can't be asked for *that*
    /// rung, only for its best. On the best tier (High) a bit-exact answer is refused — someone who
    /// chose High chose the smaller file. Uses ``SourceRegistry/active()``, not the playback list:
    /// a download isn't budgeted by the streaming ceiling.
    public func forDownload(_ target: TrackMatcher.Target, request: StreamRequest = .download(.lossless)) async throws -> ResolvedStream? {
        guard target.title.nonBlank != nil else { return nil }
        let target = await enrichedTarget(target)
        let wantsLossless: Bool
        switch request.tier {
        case .lossless: wantsLossless = true
        case .best: wantsLossless = false
        case .capped: return nil
        }
        let active = registry.active().filter { request.permits($0.kind) && $0.allowsDownloads }
        // An absent (disabled) YouTube means everything enabled outranks it.
        let youtubeId = active.first { $0.kind == .youtube }?.configId ?? ""
        let ranked = Self.rankedAbove(youtubeId, active)
        guard !ranked.isEmpty else { return nil }
        if wantsLossless, let (source, manual) = await resolveManualMapping(for: target, active: active, request: request, provesFirstBytes: true) {
            SourcesLog.d("manual lossless download: '\(target.title)' from \(source.displayName) at \(manual.format.summary)")
            return manual
        }
        let strictLength = target.durationSec != nil
        let bitExact = wantsLossless ? ranked.filter { $0.kind.canServeLossless } : []
        let elsewhere = ranked.filter { source in !bitExact.contains { $0 === source } }

        // Asked now, read at the end, raced: these differ in speed by two orders of magnitude and
        // the whole lookup is on a clock. Each candidate must answer first-byte reachability so
        // TLS-broken or dead mirrors fall through cleanly before a download starts.
        async let elsewhereBest = bestAcross(
            elsewhere, target, .best,
            waitForAll: true, strictLength: strictLength, provesFirstBytes: true,
            accept: { source, stream in
                let ok = wantsLossless || stream.format.isLossless != true
                if !ok { SourcesLog.d("\(source.displayName) offered \(stream.format.summary); more than this download asked for") }
                return ok
            }
        )

        var best: (MusicSource, ResolvedStream)?
        for source in bitExact {
            guard let stream = try await matchAndStream(source, target, request.tier, waitForAll: true, strictLength: strictLength) else {
                continue
            }
            guard await firstBytesArrive(stream) else {
                SourcesLog.w("\(source.displayName)'s download URL for '\(target.title)' failed reachability check; skipping")
                continue
            }
            // Hi-Res and Dolby Atmos sit at the top of the ladder; if a higher-ranked source
            // returns plain CD lossless, keep checking remaining bit-exact sources for Hi-Res.
            if stream.format.isHiRes || stream.format.isDolbyAtmos {
                SourcesLog.d("download: '\(target.title)' from \(source.displayName) at \(stream.format.summary)")
                return stream
            }
            if stream.format.isLossless == true {
                SourcesLog.d("\(source.displayName) offered \(stream.format.summary) to download; checking remaining lossless sources for Hi-Res")
            } else {
                SourcesLog.d("\(source.displayName) offered \(stream.format.summary) to download; not lossless or Dolby")
            }
            if Self.isBetter(stream.format, than: best?.1.format) { best = (source, stream) }
        }
        if let (source, stream) = best, stream.format.isLossless == true || stream.format.isDolbyAtmos {
            SourcesLog.d("download: '\(target.title)' from \(source.displayName) at \(stream.format.summary)")
            return stream
        }
        if let (source, stream) = try await elsewhereBest, Self.isBetter(stream.format, than: best?.1.format) {
            best = (source, stream)
        }
        guard let (winner, chosen) = best else { return nil }
        guard Self.beatsYouTubeAac(chosen.format) else {
            SourcesLog.d("best offered for '\(target.title)' is \(winner.displayName)'s \(chosen.format.summary); taking YouTube's AAC over that")
            return nil
        }
        SourcesLog.d("download: '\(target.title)' from \(winner.displayName) at \(chosen.format.summary), over YouTube's AAC")
        return chosen
    }

    /// Whether anything outranks YouTube right now — answerable from the source list alone, which
    /// lets the cache and read-ahead decide how to treat a YouTube id before asking anyone.
    public func canSubstituteForYouTube(_ request: StreamRequest) -> Bool {
        (registry.activeForPlayback(request).firstIndex { $0.kind == .youtube } ?? 0) > 0
    }

    // MARK: Manual lossless version selection

    /// Enabled non-YouTube sources capable of serving lossless / Hi-Res streams, in user rank order.
    public func losslessCandidateSources() -> [MusicSource] {
        registry.active().filter { $0.kind != .youtube && $0.kind.canServeLossless }
    }

    /// Initial query + canonical-enriched target for ``LosslessVersionPickerSheet``.
    public struct PickerBootstrap: Sendable {
        public let query: String
        public let target: TrackMatcher.Target
    }

    /// Produces a clean initial search string for the manual lossless picker by stripping noisy
    /// YouTube suffixes (Official MV, movie theme subtitles, verbose bracketed version tags, etc.)
    /// from the song title.
    public static func initialPickerQuery(for song: Song) -> String {
        let cleanedTitle: String = TrackMatcher.pickerSearchableTitle(song.title, artist: song.artist)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePart: String = cleanedTitle.isEmpty
            ? song.title.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleanedTitle
        let artistPart: String = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return artistPart.isEmpty ? titlePart : "\(titlePart) \(artistPart)"
    }

    /// Resolves the best initial query and target for the manual lossless picker: when a song has
    /// a localized/CJK artist name (e.g. `If You Could See Me Now · 手創樂團`), fetches or reuses
    /// cached canonical `hl=en / gl=US` metadata so the picker pre-fills `"If You Could See Me Now The Script"`.
    public func resolvePickerBootstrap(for song: Song) async -> PickerBootstrap {
        rememberThumbnail(song.thumbnailUrl, for: song.videoId)
        let baseTarget = TrackMatcher.targetOf(song)
        let fallbackQuery = Self.initialPickerQuery(for: song)
        let shouldRestoreCanonical = TrackMatcher.hasLocalizedArtistWithLatinTitle(title: song.title, artist: song.artist)
            || TrackMatcher.containsCJK(song.artist)
        guard shouldRestoreCanonical,
              let lookup = environment.canonicalMetadata,
              !song.videoId.isEmpty,
              SourceRegistry.parseTrackKey(song.videoId) == nil else {
            return PickerBootstrap(query: fallbackQuery, target: baseTarget)
        }
        let found: CanonicalTrackInfo?
        do {
            found = (try await withTimeout(1.8) {
                await lookup(song.videoId)
            }) ?? nil
        } catch {
            found = nil
        }
        guard let canonical = found else {
            return PickerBootstrap(query: fallbackQuery, target: baseTarget)
        }
        let enriched = baseTarget.withCanonical(canonical)
        let canonicalArtist = canonical.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonicalArtist.isEmpty else {
            return PickerBootstrap(query: fallbackQuery, target: enriched)
        }
        // Prefer canonical English/non-CJK artist when the display artist is localized CJK.
        let useCanonicalArtist = canonicalArtist.caseInsensitiveCompare(song.artist.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame
            && (!TrackMatcher.containsCJK(canonicalArtist) || TrackMatcher.hasLocalizedArtistWithLatinTitle(title: song.title, artist: song.artist))
        guard useCanonicalArtist else {
            return PickerBootstrap(query: fallbackQuery, target: enriched)
        }
        let preferredTitleRaw = TrackMatcher.containsCJK(song.title)
            ? (canonical.title.nonBlank ?? song.title)
            : song.title
        let cleanedTitle = TrackMatcher.pickerSearchableTitle(preferredTitleRaw, artist: canonicalArtist)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let titlePart = cleanedTitle.isEmpty
            ? preferredTitleRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleanedTitle
        let resolvedQuery = titlePart.isEmpty ? canonicalArtist : "\(titlePart) \(canonicalArtist)"
        return PickerBootstrap(query: resolvedQuery, target: enriched)
    }

    private func rememberThumbnail(_ url: String?, for videoId: String?) {
        guard let videoId = videoId?.nonBlank,
              let url = url?.nonBlank,
              SourceRegistry.parseTrackKey(videoId) == nil else { return }
        lookupsLock.withLock {
            knownThumbnails[videoId] = url
            knownThumbnailOrder.removeAll { $0 == videoId }
            knownThumbnailOrder.append(videoId)
            while knownThumbnailOrder.count > Self.maxKnownThumbnails {
                let oldest = knownThumbnailOrder.removeFirst()
                knownThumbnails.removeValue(forKey: oldest)
            }
        }
    }

    private func resolvedThumbnailURL(for target: TrackMatcher.Target) -> String? {
        if let direct = target.thumbnailUrl?.nonBlank { return direct }
        guard let videoId = target.videoId?.nonBlank else { return nil }
        return lookupsLock.withLock { knownThumbnails[videoId] }
    }

    /// Streams candidate lists incrementally as each enabled lossless-capable source finishes
    /// searching (each capped at ``candidateSearchTimeout``, ~4.5s), so results from the fastest
    /// addon appear immediately instead of waiting for the slowest server to time out.
    public func searchLosslessCandidatesStream(
        query: String,
        target: TrackMatcher.Target? = nil,
        limit: Int = 10
    ) -> AsyncStream<[LosslessCandidate]> {
        let trimmed: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources: [MusicSource] = losslessCandidateSources()
        guard !trimmed.isEmpty, limit > 0, !sources.isEmpty else {
            return AsyncStream { continuation in
                continuation.yield([])
                continuation.finish()
            }
        }
        let perSourceLimit: Int = max(limit, 8)
        let matcherTarget: TrackMatcher.Target? = target
        return AsyncStream { continuation in
            let work = Task {
                await withTaskGroup(of: (Int, [LosslessCandidate]).self) { group in
                    for (rank, source) in sources.enumerated() {
                        group.addTask {
                            let candidates: [LosslessCandidate] = await self.fetchCandidates(
                                from: source,
                                query: trimmed,
                                target: matcherTarget,
                                limit: perSourceLimit
                            )
                            return (rank, candidates)
                        }
                    }
                    var received: [(Int, [LosslessCandidate])] = []
                    for await pair in group {
                        if Task.isCancelled { break }
                        received.append(pair)
                        let sorted: [(Int, [LosslessCandidate])] = received.sorted { $0.0 < $1.0 }
                        let merged: [LosslessCandidate] = Self.mergeCandidates(sorted, limit: limit)
                        if !merged.isEmpty {
                            continuation.yield(merged)
                        }
                    }
                    if !Task.isCancelled {
                        let sorted: [(Int, [LosslessCandidate])] = received.sorted { $0.0 < $1.0 }
                        continuation.yield(Self.mergeCandidates(sorted, limit: limit))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                work.cancel()
            }
        }
    }

    /// Searches all enabled lossless-capable sources for candidate recordings matching `query`.
    /// Passing `target` lightly ranks each source's results on initial open without filtering out
    /// alternate editions (Live / Acoustic / Remastered / Clean / Explicit).
    public func searchLosslessCandidates(
        query: String,
        target: TrackMatcher.Target? = nil,
        limit: Int = 10
    ) async -> [LosslessCandidate] {
        var latest: [LosslessCandidate] = []
        for await batch in searchLosslessCandidatesStream(query: query, target: target, limit: limit) {
            latest = batch
        }
        return latest
    }

    private static func mergeCandidates(_ perSourceResults: [(Int, [LosslessCandidate])], limit: Int) -> [LosslessCandidate] {
        var merged: [LosslessCandidate] = []
        var maxCount = 0
        for (_, list) in perSourceResults {
            if list.count > maxCount { maxCount = list.count }
        }
        var seenGlobal: Set<String> = []
        if maxCount > 0 {
            for idx in 0..<maxCount {
                for (_, list) in perSourceResults where idx < list.count {
                    let item: LosslessCandidate = list[idx]
                    if seenGlobal.insert(item.id).inserted {
                        merged.append(item)
                    }
                    if merged.count >= limit { return merged }
                }
            }
        }
        return merged
    }

    private func fetchCandidates(
        from source: MusicSource,
        query: String,
        target: TrackMatcher.Target?,
        limit: Int
    ) async -> [LosslessCandidate] {
        let fetched: [Song]
        do {
            // Pass `target: nil` so addons always honor the user's exact typed keywords.
            let answer: [Song]? = try await withTimeout(Self.candidateSearchTimeout) {
                try await source.search(query, limit: limit, waitForAll: true, tier: .lossless, target: nil)
            }
            fetched = answer ?? []
        } catch {
            fetched = []
        }
        let orderedSongs: [Song]
        if let target, !fetched.isEmpty {
            let matched: [Song] = TrackMatcher.ranked(fetched, target)
            var seenMatched: Set<String> = []
            for song in matched { seenMatched.insert(song.videoId) }
            var cleanRemainder: [Song] = []
            var modifiedRemainder: [Song] = []
            for song in fetched where !seenMatched.contains(song.videoId) {
                if TrackMatcher.hasDisallowedModification(candidate: song, target: target) {
                    modifiedRemainder.append(song)
                } else {
                    cleanRemainder.append(song)
                }
            }
            // Keep clean candidates at the top; only show remixes/covers/unofficial uploads at
            // the bottom if no clean candidates exist on initial open.
            let cleanPool = matched + cleanRemainder
            orderedSongs = cleanPool.isEmpty ? modifiedRemainder : cleanPool
        } else {
            orderedSongs = fetched
        }
        let configId: String = source.configId
        let displayName: String = source.displayName
        let addonSource: AddonSource? = source as? AddonSource
        var built: [LosslessCandidate] = []
        var seenIds: Set<String> = []
        for song in orderedSongs {
            let rawTrackId: String = SourceRegistry.parseTrackKey(song.videoId)?.trackId ?? song.videoId
            guard !rawTrackId.isEmpty, seenIds.insert(rawTrackId).inserted else { continue }
            let hint: String = addonSource?.cachedQualityHint(for: rawTrackId)
                ?? LosslessCandidate.formatHintLabel(
                    audioQuality: "",
                    format: "",
                    isDolbyAtmos: song.sourceQuality == .dolby,
                    fallback: song.sourceQuality
                )
            let candidate = LosslessCandidate(
                sourceConfigId: configId,
                sourceDisplayName: displayName,
                trackId: rawTrackId,
                title: song.title,
                artist: song.artist,
                albumName: song.albumName,
                thumbnailUrl: song.thumbnailUrl,
                durationText: song.durationText,
                durationSec: TrackMatcher.secondsOf(song.durationText),
                isExplicit: song.isExplicit == true,
                sourceQuality: song.sourceQuality,
                qualityLabel: hint
            )
            built.append(candidate)
        }
        return built
    }

    /// Resolves a specific track `(configId, trackId)` on the lossless tier without automatic
    /// duration filtering. When `fresh` is true (explicit user selection), clears stale completed
    /// calls on that source first and falls back from `.lossless` to `.best` if needed.
    public func resolveSpecificTrack(
        configId: String,
        trackId: String,
        videoId: String? = nil,
        fresh: Bool = false
    ) async -> ResolvedStream? {
        let result = await resolveSpecificTrackDetailed(
            configId: configId,
            trackId: trackId,
            videoId: videoId,
            fresh: fresh
        )
        return result.stream
    }

    /// Same as ``resolveSpecificTrack(configId:trackId:videoId:fresh:)`` but also returns a short
    /// diagnostic reason when no playable stream could be obtained.
    public func resolveSpecificTrackDetailed(
        configId: String,
        trackId: String,
        videoId: String? = nil,
        fresh: Bool = true
    ) async -> (stream: ResolvedStream?, errorDetail: String?) {
        guard !configId.isEmpty, !trackId.isEmpty else {
            return (nil, "Invalid source or track ID")
        }
        let source: MusicSource? = registry.instance(configId) ?? registry.active().first(where: { $0.configId == configId })
        guard let source, source.kind != .youtube else {
            return (nil, "Source is disabled or unavailable")
        }
        if fresh {
            await source.clearAllTrackCalls()
        }
        let tiers: [StreamRequest.Tier] = [.lossless, .best]
        var lastError: String?
        for tier in tiers {
            do {
                let fetched: ResolvedStream?? = try await withTimeout(Self.candidateStreamTimeout) {
                    try await source.stream(trackId: trackId, tier: tier)
                }
                if let unwrapped = fetched, var stream = unwrapped {
                    stream.sourceConfigId = configId
                    if let videoId, !videoId.isEmpty {
                        ManualLosslessMappingStore.shared.recordCandidate(
                            videoId: videoId,
                            sourceConfigId: configId,
                            trackId: trackId
                        )
                        if stream.format.isLossless == true || stream.format.isDolbyAtmos {
                            PersistentLosslessMatchStore.shared.save(
                                PersistentLosslessMatch(
                                    trackID: videoId,
                                    matchedSourceID: configId,
                                    sourceDisplayName: source.displayName,
                                    externalTrackID: trackId,
                                    qualityInfo: stream.format.summary,
                                    isDolbyAtmos: stream.format.isDolbyAtmos,
                                    matchedTitle: "",
                                    matchedArtist: "",
                                    durationSeconds: stream.durationSeconds
                                )
                            )
                        }
                    }
                    return (stream, nil)
                }
                if fetched == nil {
                    lastError = "\(source.displayName) timed out"
                }
            } catch is CancellationError {
                return (nil, nil)
            } catch {
                lastError = error.localizedDescription
                SourcesLog.w("\(source.displayName) manual stream (\(tier)) failed for \(trackId): \(error.localizedDescription)")
            }
        }
        return (nil, lastError ?? "\(source.displayName) returned no stream")
    }

    /// Checks whether the listener pinned a specific lossless candidate for `target.videoId`.
    /// Honored only when the request allows lossless (`request.tier == .lossless`) and the pinned
    /// source is currently active in `active`.
    private func resolveManualMapping(
        for target: TrackMatcher.Target,
        active: [MusicSource],
        request: StreamRequest,
        provesFirstBytes: Bool
    ) async -> (MusicSource, ResolvedStream)? {
        guard request.tier == .lossless,
              let videoId = target.videoId?.nonBlank,
              SourceRegistry.parseTrackKey(videoId) == nil,
              let mapping = ManualLosslessMappingStore.shared.mapping(for: videoId),
              let source = active.first(where: { $0.configId == mapping.sourceConfigId && $0.kind != .youtube })
        else { return nil }
        let fetched: ResolvedStream?
        do {
            fetched = try await attempt(source, { try await source.stream(trackId: mapping.trackId, tier: .lossless) })
        } catch {
            fetched = nil
        }
        guard var stream = fetched else {
            SourcesLog.w("manual lossless mapping \(source.displayName)/\(mapping.trackId) returned no stream for '\(target.title)'; falling back")
            return nil
        }
        stream.sourceConfigId = source.configId
        if provesFirstBytes, !(await firstBytesArrive(stream, timeout: Self.upgradeFirstBytesTimeout)) {
            SourcesLog.w("manual lossless mapping \(source.displayName)/\(mapping.trackId) failed reachability for '\(target.title)'; falling back")
            return nil
        }
        ManualLosslessMappingStore.shared.recordCandidate(videoId: videoId, sourceConfigId: source.configId, trackId: mapping.trackId)
        let spec: String = LosslessCandidate.formatSpecLabel(from: stream.format)
        if !spec.isEmpty {
            ManualLosslessMappingStore.shared.updateFormatLabel(spec, for: videoId, sourceConfigId: source.configId, trackId: mapping.trackId)
        }
        return (source, stream)
    }

    // MARK: Layer-1 Persistent Match Direct Resolution & Next-Track Pre-Resolve

    /// Resolves a previously matched track directly via `source.stream(trackId: match.externalTrackID)`
    /// in 1 step, skipping `/search` and fuzzy matching completely. If the source reports HTTP 404
    /// (`.notFound`) for that ID, the stale Layer-1 entry is automatically evicted so normal search runs.
    private func resolvePersistentMatch(
        for target: TrackMatcher.Target,
        candidates: [MusicSource],
        playing: StreamFormat?,
        provesFirstBytes: Bool,
        firstBytesTimeout: TimeInterval
    ) async -> (MusicSource, ResolvedStream)? {
        guard let match = PersistentLosslessMatchStore.shared.match(for: target),
              let source = candidates.first(where: { $0.configId == match.matchedSourceID && $0.kind.canServeLossless }) else {
            return nil
        }
        guard !SourceWarmupManager.shared.isSessionExpiredOrRejected(source.configId) else {
            return nil
        }
        let started = ContinuousClock.now
        let fetched: ResolvedStream?
        do {
            let wrapped: ResolvedStream?? = try await withTimeout(Self.persistentMatchStreamTimeout) {
                try await source.stream(trackId: match.externalTrackID, tier: .lossless)
            }
            fetched = wrapped ?? nil
        } catch is CancellationError {
            return nil
        } catch {
            SourcesLog.w("persistent-match: \(source.displayName)/\(match.externalTrackID) failed for '\(target.title)': \(error.localizedDescription)")
            return nil
        }
        guard var stream = fetched else {
            if let addon = source as? AddonSource, addon.wasStreamNotFound(trackId: match.externalTrackID) {
                PersistentLosslessMatchStore.shared.invalidate(
                    for: target,
                    sourceConfigId: match.matchedSourceID,
                    externalTrackID: match.externalTrackID
                )
            }
            SourcesLog.d("persistent-match: \(source.displayName)/\(match.externalTrackID) returned no stream for '\(target.title)'; falling back to search")
            return nil
        }
        stream.sourceConfigId = source.configId
        if stream.durationSeconds == nil {
            stream.durationSeconds = match.durationSeconds ?? target.durationSec
        }
        guard stream.format.isLossless == true || stream.format.isDolbyAtmos else {
            PersistentLosslessMatchStore.shared.invalidate(
                for: target,
                sourceConfigId: match.matchedSourceID,
                externalTrackID: match.externalTrackID
            )
            return nil
        }
        if let playing, !Self.worthSwapping(stream.format, playing: playing) {
            return nil
        }
        if provesFirstBytes {
            let verdict = await firstBytesVerdict(stream, timeout: min(firstBytesTimeout, 6.0))
            if let verdict {
                SourcesLog.w("persistent-match: \(source.displayName)/\(match.externalTrackID) failed reachability (\(verdict)) for '\(target.title)'; falling back")
                return nil
            }
        }
        let elapsedMs = Int(TrackLog.ms(since: started))
        SourceWarmupManager.shared.recordSuccess(
            configId: source.configId,
            displayName: source.displayName,
            baseUrl: source.config?.baseUrl ?? "",
            detail: nil,
            latencyMs: elapsedMs,
            supportsLossless: true,
            supportsHiRes: stream.format.isHiRes
        )
        LosslessUpgradeDiagnostics.shared.recordSuccess(videoId: target.videoId, plugin: source.displayName)
        if let videoId = target.videoId?.nonBlank {
            ManualLosslessMappingStore.shared.recordCandidate(videoId: videoId, sourceConfigId: source.configId, trackId: match.externalTrackID)
            PersistentLosslessMatchStore.shared.touch(
                trackID: videoId,
                qualityInfo: stream.format.summary,
                isDolbyAtmos: stream.format.isDolbyAtmos
            )
        }
        SourcesLog.i("persistent-match HIT (1-step /stream): '\(target.title)' via \(source.displayName)/\(match.externalTrackID) (\(stream.format.summary)) in \(elapsedMs)ms")
        return (source, stream)
    }

    /// Lightweight background pre-resolution for the next track in queue.
    /// Runs only after the current track has played stably (≥ 4 s) and its own lossless state is
    /// settled. Skips immediately when the next track is already in Layer-2 (local file) or Layer-1
    /// (persistent match). Downloads ZERO audio bytes — only resolves metadata/URL into Layer-1 +
    /// session URL cache so advancing to the next song upgrades almost instantaneously.
    public func preResolveMatchForNextTrack(_ target: TrackMatcher.Target, request: StreamRequest) async {
        guard request.tier == .lossless,
              !target.isVideo,
              target.title.nonBlank != nil,
              AudioRouteLosslessGate.allowsLosslessForCurrentRoute else { return }
        guard let videoId = target.videoId?.nonBlank,
              SourceRegistry.parseTrackKey(videoId) == nil else { return }
        let atmos = await environment.atmosWanted()
        if LosslessAudioFileCache.shared.hasValidFile(for: videoId, atmosAllowed: atmos) {
            return
        }
        if ManualLosslessMappingStore.shared.mapping(for: videoId) != nil {
            return
        }
        let active = registry.activeForPlayback(request)
        guard let youtube = active.first(where: { $0.kind == .youtube }) else { return }
        let candidates = Self.rankedAbove(youtube.configId, active).filter { $0.kind.canServeLossless }
        guard !candidates.isEmpty else { return }

        let activeIds = Set(candidates.map(\.configId))
        let fingerprint = LosslessResolutionCache.sourceFingerprint(of: candidates)
        if case .hit = LosslessResolutionCache.shared.lookup(target: target, activeConfigIds: activeIds, sourceFingerprint: fingerprint) {
            return
        }
        // Already persisted in Layer 1: warm only the signed URL in the background (1 lightweight JSON call).
        if let existing = PersistentLosslessMatchStore.shared.match(for: target),
           let source = candidates.first(where: { $0.configId == existing.matchedSourceID }),
           !SourceWarmupManager.shared.isSessionExpiredOrRejected(source.configId) {
            if let (resolvedSource, stream) = await resolvePersistentMatch(
                for: target,
                candidates: [source],
                playing: nil,
                provesFirstBytes: false,
                firstBytesTimeout: 5.0
            ) {
                LosslessResolutionCache.shared.storeHit(stream: stream, pluginName: resolvedSource.displayName, for: target)
                SourcesLog.d("next-track pre-resolve (Layer-1 URL warm): '\(target.title)' ready via \(resolvedSource.displayName)")
            }
            return
        }

        // Only probe the #1 ranked healthy lossless source so we never spam backups for upcoming tracks.
        guard let primary = candidates.first(where: { !SourceWarmupManager.shared.isSessionExpiredOrRejected($0.configId) }) else {
            return
        }
        let started = ContinuousClock.now
        let enriched = await enrichedTarget(target)
        guard !Task.isCancelled else { return }
        let found: ResolvedStream?
        do {
            let wrapped: ResolvedStream?? = try await withTimeout(Self.perSourceStartRaceTimeout) {
                try await self.matchAndStream(
                    primary,
                    enriched,
                    .lossless,
                    waitForAll: false,
                    strictLength: enriched.durationSec != nil,
                    requireSharedArtist: true,
                    atmosWanted: atmos
                )
            }
            found = wrapped ?? nil
        } catch {
            return
        }
        guard !Task.isCancelled,
              let stream = found,
              stream.format.isLossless == true || stream.format.isDolbyAtmos else { return }
        LosslessResolutionCache.shared.storeHit(stream: stream, pluginName: primary.displayName, for: target)
        SourcesLog.i("next-track pre-resolve HIT: '\(target.title)' cached via \(primary.displayName) (\(stream.format.summary)) in \(TrackLog.ms(since: started))ms")
    }

    // MARK: The race

    /// The best stream `sources` can serve for `target` — all asked at once — with the source that
    /// answered, or nil.
    ///
    /// Raced, not queued: measured on '9:45', JioSaavn answered in ~0.4 s and an addon in ~13.5 s,
    /// and queued behind it JioSaavn's 320 lost to YouTube every time. Rank still decides who is
    /// asked and breaks ties between answers that arrive together: once a usable answer is in, the
    /// others get ``coalesceWindow`` to cross the line and the best of those present wins (Android
    /// folded in whatever had already completed at that instant; Swift task groups can't poll, so
    /// "already completed" is "completed within a few milliseconds"). Then the rest are cancelled
    /// — unless `waitForAll`, the patient upgrade path, which must not let a fast lower tier cancel
    /// a later, better rendition.
    ///
    /// With `provesFirstBytes` (a track's start, and the copy an upgrade swaps in), an answer counts
    /// only once its server has sent audio (``firstBytesArrive(_:)``): a URL is not sound, and a
    /// dead one falls to the next source.
    func bestAcross(
        _ sources: [MusicSource],
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        waitForAll: Bool = false,
        strictLength: Bool = false,
        requireSharedArtist: Bool = false,
        provesFirstBytes: Bool = false,
        patience: TimeInterval? = nil,
        firstBytesTimeout: TimeInterval = SourceResolver.firstBytesTimeout,
        accept: @escaping @Sendable (MusicSource, ResolvedStream) -> Bool = { _, _ in true }
    ) async throws -> (MusicSource, ResolvedStream)? {
        guard !sources.isEmpty else { return nil }
        enum Event: Sendable {
            case answer(Int, ResolvedStream?)
            case settle
        }
        let atmos = await environment.atmosWanted()
        return try await withThrowingTaskGroup(of: Event.self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    // One line per source asked, answer or not: a source that had nothing, or was
                    // cut off by another's answer, otherwise leaves no trace at all.
                    let asked = ContinuousClock.now
                    do {
                        var stream = try await self.matchAndStream(
                            source, target, tier,
                            waitForAll: waitForAll, strictLength: strictLength,
                            requireSharedArtist: requireSharedArtist, atmosWanted: atmos
                        )
                        SourcesLog.d("\(source.displayName) answered '\(target.title)' with \(stream?.format.summary ?? "nothing") "
                            + "in \(TrackLog.ms(since: asked))ms")
                        // Weighed before it is proved: no request for a copy that wouldn't be taken.
                        if let found = stream, !accept(source, found) { stream = nil }
                        if provesFirstBytes, let found = stream {
                            let verdict = await self.firstBytesVerdict(found, timeout: firstBytesTimeout)
                            let sounded = verdict == nil
                            try Task.checkCancellation()
                            SourcesLog.d("\(source.displayName)'s copy of '\(target.title)' "
                                + (sounded ? "sent its first bytes" : "sent no audio; passing over it")
                                + " at \(TrackLog.ms(since: asked))ms")
                            if !sounded {
                                stream = nil
                                if tier == .lossless, let verdict {
                                    LosslessUpgradeDiagnostics.shared.record(videoId: target.videoId, plugin: source.displayName, verdict)
                                }
                            }
                        }
                        return .answer(index, stream)
                    } catch {
                        SourcesLog.d("\(source.displayName) stopped looking for '\(target.title)' after \(TrackLog.ms(since: asked))ms"
                            + (error is CancellationError ? " (no longer needed)" : ": \(error.localizedDescription)"))
                        throw error
                    }
                }
            }
            defer { group.cancelAll() }
            var best: (index: Int, stream: ResolvedStream)?
            var settling = false
            var outstanding = sources.count
            while let event = try await group.next() {
                switch event {
                case .settle:
                    return best.map { (sources[$0.index], $0.stream) }
                case .answer(let index, let stream):
                    outstanding -= 1
                    guard let stream else { break }
                    // Ties go to rank: an equal stream from a lower-ranked source doesn't displace.
                    if best == nil || Self.isBetter(stream.format, than: best!.stream.format)
                        || (!Self.isBetter(best!.stream.format, than: stream.format) && index < best!.index) {
                        best = (index, stream)
                    }
                    // Waiting for all, a `patience` still bounds how long a usable answer waits on
                    // the rest: one source that stops answering mustn't hold it for its timeouts.
                    if let settleAfter = waitForAll ? patience : Optional(Self.coalesceWindow), !settling, outstanding > 0 {
                        settling = true
                        group.addTask {
                            try? await Task.sleep(nanoseconds: UInt64(settleAfter * 1_000_000_000))
                            return .settle
                        }
                    }
                }
                if outstanding == 0 { break }
            }
            return best.map { (sources[$0.index], $0.stream) }
        }
    }

    /// Enriches a target with the listener's current lossless edition preference (Explicit vs Clean)
    /// and, when localized (`hl=zh-TW`), its canonical (`hl=en`) title and artist via the injected
    /// `canonicalMetadata` lookup (cached by `videoId`, bounded to 2.5 s so it never stalls playback).
    private func enrichedTarget(_ target: TrackMatcher.Target, force: Bool = false) async -> TrackMatcher.Target {
        var target = target
        target.editionPreference = await environment.losslessEditionPreference()
        guard target.alternateArtist == nil,
              let lookup = environment.canonicalMetadata,
              let videoId = target.videoId?.nonBlank,
              SourceRegistry.parseTrackKey(videoId) == nil,
              force || target.hasNonASCIIMetadata else {
            return target
        }
        let found: CanonicalTrackInfo?
        do {
            found = (try await withTimeout(Self.canonicalMetadataTimeout) {
                await lookup(videoId)
            }) ?? nil
        } catch {
            found = nil
        }
        guard let canonical = found else { return target }
        let enriched = target.withCanonical(canonical)
        if enriched.alternateArtist != nil || enriched.alternateTitle != nil {
            SourcesLog.d("canonical metadata for '\(target.title)' by '\(target.artist)' → '\(canonical.title)' by '\(canonical.artist)'")
        }
        return enriched
    }

    /// Searches `source` for `target` and streams it if an answer really is that recording.
    ///
    /// Each matcher query is tried in turn: the first failing is usually the catalogue disagreeing
    /// about how a track is *filed*. A source that throws gets no second chance — that is its
    /// server having a problem.
    func matchAndStream(
        _ source: MusicSource,
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        waitForAll: Bool = false,
        strictLength: Bool = false,
        requireSharedArtist: Bool = false,
        atmosWanted: Bool? = nil
    ) async throws -> ResolvedStream? {
        // The lookup itself is `matchAndStreamLookup`, untouched; this wrapper only notes how a
        // lossless lookup ended, for the Audio Pipeline sheet.
        let probe = LosslessProbe()
        let found = try await matchAndStreamLookup(
            source, target, tier,
            waitForAll: waitForAll, strictLength: strictLength,
            requireSharedArtist: requireSharedArtist, atmosWanted: atmosWanted, probe: probe
        )
        Self.noteLosslessOutcome(source: source, videoId: target.videoId, tier: tier, found: found, probe: probe)
        return found
    }

    /// Reports one source's lossless lookup to ``LosslessUpgradeDiagnostics``. Never alters a result.
    private static func noteLosslessOutcome(
        source: MusicSource, videoId: String?, tier: StreamRequest.Tier, found: ResolvedStream?, probe: LosslessProbe
    ) {
        guard tier == .lossless, source.kind != .youtube else { return }
        let diagnostics = LosslessUpgradeDiagnostics.shared
        guard let found else {
            let reason: LosslessUpgradeDiagnostics.Reason = probe.failure ?? (probe.emptyStream ? .emptyStream : .noMatch)
            diagnostics.record(videoId: videoId, plugin: source.displayName, reason)
            return
        }
        if found.format.isLossless == true || found.format.isDolbyAtmos {
            diagnostics.recordSuccess(videoId: videoId, plugin: source.displayName)
        } else {
            diagnostics.record(videoId: videoId, plugin: source.displayName, .lossyOnly(found.format.summary))
        }
    }

    private func matchAndStreamLookup(
        _ source: MusicSource,
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        waitForAll: Bool = false,
        strictLength: Bool = false,
        requireSharedArtist: Bool = false,
        atmosWanted: Bool? = nil,
        probe: LosslessProbe
    ) async throws -> ResolvedStream? {
        let atmos: Bool
        if let atmosWanted { atmos = atmosWanted } else { atmos = await environment.atmosWanted() }
        var target = target
        target.editionPreference = await environment.losslessEditionPreference()
        var queryResultsCache: [String: [Song]] = [:]
        let useLosslessTitleFirst = tier == .lossless && source.kind != .youtube
        func runQueries(for currentTarget: TrackMatcher.Target) async throws -> ResolvedStream? {
            var evaluatedInPass: Set<String> = []
            var deferredVisualPool: [Song] = []
            var seenVisualIds: Set<String> = []
            // Only for the strict background upgrade: a valid catalogue row may return
            // no stream or a below-tier copy. Try one more distinct query, not the whole
            // catalogue again, and never open an already attempted recording twice.
            let retryBelowTier = useLosslessTitleFirst && strictLength
            var retryPending = false
            var attemptedIDs: Set<String> = []
            var previousFloor: ResolvedStream?
            let plannedQueries = useLosslessTitleFirst
                ? TrackMatcher.losslessSearchQueries(currentTarget)
                : TrackMatcher.searchQueries(currentTarget)

            for searchQuery in plannedQueries {
                let query = searchQuery.query
                let cacheKey = query.lowercased()
                if !evaluatedInPass.insert(cacheKey).inserted { continue }
                let isRetry = retryPending
                let candidates: [Song]
                if let cached = queryResultsCache[cacheKey] {
                    candidates = cached
                } else {
                    // For lossless addons, send pure `?q=` (`target: nil`) identical to the manual
                    // lossless picker so extra `title=` / `artist=` parameters never cause empty
                    // results on parenthetical titles or single-word title queries.
                    let queryHint: TrackMatcher.Target? = useLosslessTitleFirst ? nil : TrackMatcher.Target(
                        searchQuery.titleHint,
                        searchQuery.artistHint,
                        durationSec: currentTarget.durationSec,
                        album: currentTarget.album,
                        isExplicit: currentTarget.isExplicit,
                        isVideo: currentTarget.isVideo,
                        videoId: currentTarget.videoId,
                        editionPreference: currentTarget.editionPreference,
                        thumbnailUrl: currentTarget.thumbnailUrl
                    )
                    guard let fetched = try await attempt(source, {
                        try await source.search(query, limit: Self.matchCandidates, waitForAll: waitForAll, tier: tier, target: queryHint)
                    }, onFailure: { probe.failure = LosslessUpgradeDiagnostics.reason(from: $0) }) else { return previousFloor }
                    queryResultsCache[cacheKey] = fetched
                    candidates = fetched
                }
                // Reject Remix / Nightcore / Cover / Guitar / Acoustic / Live / Tribute / Slowed /
                // Sped Up / Instrumental / Karaoke / 8D / Tłumaczenie / Official Video /
                // Lyric Video / Official Audio candidates whenever the target itself lacks them.
                let filteredCandidates = candidates.filter {
                    !TrackMatcher.hasDisallowedModification(candidate: $0, target: currentTarget)
                }
                var matches = TrackMatcher.ranked(filteredCandidates, currentTarget)
                if requireSharedArtist {
                    matches = matches.filter { TrackMatcher.sharesArtist(currentTarget, $0.artist) }
                }
                // JioSaavn can hold different audio under one title and artist on different releases.
                // With no album on the requested track there is no honest way to choose; a unique
                // fullest credit may, otherwise this source is a miss and the known-correct fallback
                // stands.
                if source.kind == .jioSaavn, TrackMatcher.hasConflictingAlbums(matches, currentTarget) {
                    guard let canonical = TrackMatcher.uniquelyMostCreditedCloseMatch(matches, currentTarget) else {
                        SourcesLog.w("\(source.displayName) returned conflicting albums for '\(currentTarget.title)'; refusing to guess")
                        continue
                    }
                    SourcesLog.d("\(source.displayName) resolved conflicting albums for '\(currentTarget.title)' using the uniquely fullest credit: '\(canonical.artist)'")
                    matches = [canonical]
                }
                // Standing in for one specific recording:
                // - When the addon states a runtime, enforce tight drift (3.5 s studio / 2.0 s take).
                // - When a lossless addon omits runtime (`durationText == nil` or `"0:00"`), allow
                //   verified non-lossy rows (FLAC/Hi-Res/Dolby or unmarked `nil` + exact title +
                //   verified artist + zero modification/packaging tags) rather than rejecting them.
                if strictLength {
                    matches = matches.filter { candidate in
                        if TrackMatcher.secondsOf(candidate.durationText) == nil {
                            return tier == .lossless
                                && source.kind != .youtube
                                && TrackMatcher.isVerifiedDurationlessLosslessMatch(candidate, currentTarget)
                        }
                        let limit = TrackMatcher.isStandardStudioMatch(candidate, currentTarget)
                            ? Self.upgradeDriftSec
                            : Self.strictVersionUpgradeDriftSec
                        return TrackMatcher.withinSeconds(candidate, currentTarget, limit)
                    }
                } else if !currentTarget.isVideo {
                    matches = matches.filter { Self.mayStartSongRow($0, currentTarget, from: source) }
                }

                if isRetry {
                    matches.removeAll { attemptedIDs.contains($0.videoId) }
                }
                if !matches.isEmpty {
                    let selected = Self.preferred(matches, target: currentTarget, wantsLossless: tier == .lossless, atmosWanted: atmos)
                    attemptedIDs.formUnion(selected.prefix(Self.streamAttempts).map(\.videoId))
                    let found = try await streamBest(source, matches, currentTarget, tier, atmosWanted: atmos, probe: probe)
                    guard retryBelowTier else { return found }
                    if let found {
                        if !found.belowRequest { return found }
                        if previousFloor == nil || Self.isBetter(found.format, than: previousFloor?.format) {
                            previousFloor = found
                        }
                    }
                    // Do not extend a failing source's request budget or retry on transport errors.
                    if isRetry || probe.failure != nil { return previousFloor }
                    retryPending = true
                    continue
                }
                if isRetry { return previousFloor }

                // Collect exact-title non-modified candidates for deferred background cover-visual
                // verification so Stage-2 artist fallback is never stalled by hashing wrong-artist
                // covers on generic single-word titles.
                if useLosslessTitleFirst {
                    let pool = TrackMatcher.visualMatchCandidates(
                        filteredCandidates,
                        target: currentTarget,
                        maxDurationDriftSec: 5
                    )
                    for item in pool where seenVisualIds.insert(item.videoId).inserted {
                        deferredVisualPool.append(item)
                    }
                }
            }

            if retryPending { return previousFloor }

            // Cover visual similarity fast-track (runs once after Stage-1 title & Stage-2 artist
            // text matching both missed, e.g. localized Chinese artist vs English catalogue artist).
            if useLosslessTitleFirst, !deferredVisualPool.isEmpty,
               let visualHit = await CoverSimilarityMatcher.bestVisualMatch(
                targetThumbnailURL: resolvedThumbnailURL(for: currentTarget),
                targetVideoId: currentTarget.videoId,
                candidates: deferredVisualPool
               ) {
                SourcesLog.i("\(source.displayName) cover-visual fast-track HIT for '\(currentTarget.title)' (\(currentTarget.artist)) -> '\(visualHit.candidate.title)' by '\(visualHit.candidate.artist)' (dHash=\(visualHit.dHashDistance), aHash=\(visualHit.aHashDistance))")
                return try await streamBest(source, [visualHit.candidate], currentTarget, tier, atmosWanted: atmos, probe: probe)
            }
            return nil
        }

        if let found = try await runQueries(for: target) { return found }
        // Smart normalized-title retry: strip `(合作演出：...)`, `(feat. ...)`, `[From ...]`,
        // `(Remastered ...)` suffixes and query clean "title + primary artist" when the source
        // responded cleanly with no match.
        if probe.failure == nil, let cleaned = TrackMatcher.cleanedRetryTarget(target) {
            SourcesLog.d("\(source.displayName): retrying '\(target.title)' with cleaned query '\(cleaned.title)' + '\(cleaned.artist)'")
            if let found = try await runQueries(for: cleaned) { return found }
        }
        // If first pass missed and canonical metadata was not yet fetched (e.g. ASCII title with
        // differently formatted artist), try a one-time canonical `hl=en` fallback.
        if probe.failure == nil, target.alternateArtist == nil, target.videoId != nil, environment.canonicalMetadata != nil {
            let fallbackTarget = await enrichedTarget(target, force: true)
            if fallbackTarget.alternateArtist != nil || fallbackTarget.alternateTitle != nil {
                if let found = try await runQueries(for: fallbackTarget) { return found }
                if let cleanedFallback = TrackMatcher.cleanedRetryTarget(fallbackTarget) {
                    if let found = try await runQueries(for: cleanedFallback) { return found }
                }
            }
        }
        return nil
    }

    /// Whether `match` is near enough to a song row's length to start it (``startDriftSec``). The
    /// matcher's 30 s, and 90 s for a credited artist, are for a video's intro and outro, and let a
    /// same-titled recording 35 s longer take the row from the right copy that answered 7 ms later.
    /// A row or a copy stating no length has nothing to compare, and stays as it was.
    private static func mayStartSongRow(_ match: Song, _ target: TrackMatcher.Target, from source: MusicSource) -> Bool {
        guard let wanted = target.durationSec, let got = TrackMatcher.secondsOf(match.durationText),
              abs(wanted - got) > startDriftSec else { return true }
        SourcesLog.d("\(source.displayName) has '\(match.title)' at \(TrackMatcher.durationText(got)), "
            + "too far from the row's \(TrackMatcher.durationText(wanted)) to start it")
        return false
    }

    /// Opens the best of `matches` that can serve `tier`: rows advertising the tier first (see
    /// ``preferred(_:target:wantsLossless:atmosWanted:)``), and what comes back is checked — a
    /// module that can't serve lossless doesn't always say so and hands back a 128 kbps MP3 with
    /// the right title. The under-quality stream is kept as a floor (the best of what was refused).
    private func streamBest(
        _ source: MusicSource,
        _ matches: [Song],
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        atmosWanted: Bool,
        probe: LosslessProbe? = nil
    ) async throws -> ResolvedStream? {
        let wantsLossless = tier == .lossless
        var settleFor: ResolvedStream?
        for match in Self.preferred(matches, target: target, wantsLossless: wantsLossless, atmosWanted: atmosWanted).prefix(Self.streamAttempts) {
            let trackId = SourceRegistry.parseTrackKey(match.videoId)?.trackId ?? match.videoId
            guard var stream = try await attempt(source, { try await source.stream(trackId: trackId, tier: tier) }, onFailure: { probe?.failure = LosslessUpgradeDiagnostics.reason(from: $0) }) else {
                probe?.emptyStream = true
                SourcesLog.d("\(source.displayName) has no stream for '\(match.title)' (\(trackId)); trying its next match, if any")
                continue
            }
            // The row knows how long the recording is; the URL doesn't.
            stream.durationSeconds = TrackMatcher.secondsOf(match.durationText) ?? stream.durationSeconds
            stream.sourceConfigId = source.configId
            let served = stream.format
            let row = "'\(match.title)' by '\(match.artist)' id='\(match.videoId)' album='\(match.albumName ?? "?")' "
                + "duration=\(match.durationText ?? "?") row=\(target.durationSec.map(TrackMatcher.durationText) ?? "?") "
                + "explicit=\(match.isExplicit.map(String.init) ?? "?")"
            if !wantsLossless || served.isLossless == true || served.isDolbyAtmos || Self.statesNothingLossy(served) {
                SourcesLog.d("\(source.displayName) matched \(row) → \(served.summary)")
                if let videoId = target.videoId?.nonBlank, SourceRegistry.parseTrackKey(videoId) == nil, source.kind != .youtube {
                    ManualLosslessMappingStore.shared.recordCandidate(videoId: videoId, sourceConfigId: source.configId, trackId: trackId)
                    if wantsLossless && (served.isLossless == true || served.isDolbyAtmos) {
                        PersistentLosslessMatchStore.shared.save(
                            PersistentLosslessMatch(
                                trackID: videoId,
                                matchedSourceID: source.configId,
                                sourceDisplayName: source.displayName,
                                externalTrackID: trackId,
                                qualityInfo: served.summary,
                                isDolbyAtmos: served.isDolbyAtmos,
                                matchedTitle: match.title,
                                matchedArtist: match.artist,
                                durationSeconds: stream.durationSeconds ?? target.durationSec
                            ),
                            target: target
                        )
                    }
                }
                return stream
            }
            SourcesLog.d("\(source.displayName) offered \(served.summary) for \(row); looking further")
            stream.belowRequest = true
            if settleFor == nil || Self.isBetter(stream.format, than: settleFor!.format) { settleFor = stream }
        }
        return settleFor
    }

    /// Whether `stream`'s server starts sending audio within ``firstBytesTimeout``: one small range
    /// with the stream's own headers, read to its first byte and dropped. A lossless copy behind a
    /// slow server (an add-on fronting another service can take seconds to its first byte) must not
    /// win a start YouTube's copy could already have made, and one whose server refuses it, or
    /// hasn't answered by then, is not one to start on or swap to. For a remote playlist it is the
    /// playlist's server that answers. A file this device converted or holds has nothing to prove.
    func firstBytesArrive(_ stream: ResolvedStream, timeout: TimeInterval = SourceResolver.firstBytesTimeout) async -> Bool {
        await firstBytesVerdict(stream, timeout: timeout) == nil
    }

    /// ``firstBytesArrive(_:timeout:)`` with the reason it said no: nil when audio arrived.
    /// Automatically retries once with `Connection: close` on a stalled/timed-out probe so a dead
    /// keep-alive socket never falsely disqualifies a healthy lossless URL.
    func firstBytesVerdict(_ stream: ResolvedStream, timeout: TimeInterval = SourceResolver.firstBytesTimeout) async -> LosslessUpgradeDiagnostics.Reason? {
        guard let scheme = stream.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let session = environment.session
        let host = stream.url.host() ?? "unknown"
        for attempt in 0..<2 {
            var request = URLRequest(url: stream.url)
            for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
            if !stream.headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
                request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
            }
            request.setValue("bytes=0-\(Self.firstBytesRange - 1)", forHTTPHeaderField: "Range")
            if attempt > 0 {
                request.setValue("close", forHTTPHeaderField: "Connection")
            }
            let attemptTimeout = attempt == 0 ? timeout : min(timeout, 4.5)
            request.timeoutInterval = attemptTimeout
            let probeRequest = request
            do {
                let verdict = try await withDeadline(attemptTimeout) { @Sendable () async throws -> LosslessUpgradeDiagnostics.Reason? in
                    let (bytes, response) = try await session.bytes(for: probeRequest)
                    defer { bytes.task.cancel() }
                    guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        SourcesLog.w("reachability probe for \(host) returned HTTP \(code)")
                        return code == 0 ? .noAudio : .http(code)
                    }
                    for try await _ in bytes { return nil }
                    SourcesLog.w("reachability probe for \(host) returned 0 bytes")
                    return .noAudio
                }
                return verdict
            } catch is CancellationError {
                return .error("cancelled")
            } catch {
                let isRetryable = (error as? URLError).map {
                    [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotLoadFromNetwork].contains($0.code)
                } ?? false
                if attempt == 0 && isRetryable && !Task.isCancelled {
                    SourcesLog.w("reachability probe stalled for \(host) (\(error.localizedDescription)); retrying once on fresh connection")
                    continue
                }
                SourcesLog.w("reachability probe failed for \(host) (timeout \(Int(attemptTimeout))s): \(error.localizedDescription)")
                return LosslessUpgradeDiagnostics.reason(from: error)
            }
        }
        return .timeout
    }

    /// Runs `block`, turning a failure into nil and a log line: a source that throws costs the
    /// *source* its turn, not the track its playback. Cancellation is rethrown.
    private func attempt<T>(_ source: MusicSource, _ block: () async throws -> T?, onFailure: ((Error) -> Void)? = nil) async throws -> T? {
        do {
            return try await block()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            onFailure?(error)
            SourcesLog.w("\(source.displayName) failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func withTimeout<T: Sendable>(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    // MARK: Rules (pure)

    /// The matching rows in the order worth opening. Length decides which recording first: when any
    /// candidate agrees with the runtime to within ``sameRecordingSec``, only those are eligible (a
    /// 185 s DJ edit once beat the 180 s album track on the strength of the word `flac`). Then,
    /// when immersive audio is wanted, the Atmos row first — a catalogue may publish the mix as its
    /// own row, and picking the row is the only way to hear it. Then lossless between equals.
    /// Stable throughout, so the matcher's confidence order survives inside each tier.
    public static func preferred(_ matches: [Song], target: TrackMatcher.Target, wantsLossless: Bool, atmosWanted: Bool) -> [Song] {
        let sameLength = matches.filter { candidate in
            if TrackMatcher.withinSeconds(candidate, target, sameRecordingSec) {
                return true
            }
            // Never let a duration-bearing lossy row discard a verified duration-less lossless row.
            return wantsLossless && TrackMatcher.isVerifiedDurationlessLosslessMatch(candidate, target)
        }
        let eligible = sameLength.isEmpty ? matches : sameLength
        let desired = TrackMatcher.desiredExplicit(for: target)
        func orderByEdition(_ rows: [Song]) -> [Song] {
            let matched = rows.filter { TrackMatcher.effectiveCandidateExplicit($0) == desired.wanted }
            let unmarked = rows.filter { TrackMatcher.effectiveCandidateExplicit($0) == nil }
            let fallback = rows.filter {
                guard let got = TrackMatcher.effectiveCandidateExplicit($0) else { return false }
                return got != desired.wanted
            }
            return matched + unmarked + fallback
        }
        if wantsLossless {
            // Lossless/Atmos always outranks explicitly lossy (AAC) rows; within each quality tier
            // preserve Explicit/Clean edition preference and TrackMatcher's clean-title ranking.
            var buckets: [[Song]] = []
            if atmosWanted, let immersive = SourceQuality.immersive {
                buckets.append(eligible.filter { $0.sourceQuality == immersive })
            }
            let immersiveTag = atmosWanted ? SourceQuality.immersive : nil
            buckets.append(eligible.filter { $0.sourceQuality == SourceQuality.hiResTag && $0.sourceQuality != immersiveTag })
            buckets.append(eligible.filter { $0.sourceQuality == .lossless && $0.sourceQuality != immersiveTag })
            buckets.append(eligible.filter { $0.sourceQuality == nil })
            buckets.append(eligible.filter {
                $0.sourceQuality != nil
                    && $0.sourceQuality != immersiveTag
                    && $0.sourceQuality != SourceQuality.hiResTag
                    && $0.sourceQuality != .lossless
            })
            return buckets.flatMap(orderByEdition)
        }
        return orderByEdition(eligible)
    }

    /// Whether `candidate` is a better rendition than `current`: immersive first (an Atmos stream
    /// is E-AC-3 and answers `isLossless == false`, so testing lossless first made the Atmos rule
    /// unreachable), then lossless (ranking Hi-Res, higher bit depth, and higher sample rate before
    /// bitrate), then bitrate. Nil `current` is beaten by anything.
    public static func isBetter(_ candidate: StreamFormat, than current: StreamFormat?) -> Bool {
        guard let current else { return true }
        if candidate.isDolbyAtmos != current.isDolbyAtmos { return candidate.isDolbyAtmos }
        if candidate.isLossless != current.isLossless { return candidate.isLossless == true }
        if candidate.isLossless == true {
            if candidate.isHiRes != current.isHiRes { return candidate.isHiRes }
            let candidateDepth = candidate.bitDepth ?? 0
            let currentDepth = current.bitDepth ?? 0
            if candidateDepth != currentDepth { return candidateDepth > currentDepth }
            let candidateRate = candidate.sampleRateHz ?? 0
            let currentRate = current.sampleRateHz ?? 0
            if candidateRate != currentRate { return candidateRate > currentRate }
        }
        return (candidate.kbps ?? 0) > (current.kbps ?? 0)
    }

    /// Whether `candidate` is enough better than `playing` to be worth a seam in the audio. Never
    /// away from an immersive mix; lossless and Atmos always; lossy only with a gain of
    /// ``upgradeMinGainKbps`` (160 → 320 clears it; 128 → 192 does not). An unmeasured side is a no.
    public static func worthSwapping(_ candidate: StreamFormat, playing: StreamFormat?) -> Bool {
        if playing?.isDolbyAtmos == true, !candidate.isDolbyAtmos { return false }
        if candidate.isLossless == true || candidate.isDolbyAtmos { return true }
        guard let gained = candidate.kbps, let base = playing?.kbps else { return false }
        return gained - base >= upgradeMinGainKbps
    }

    /// Whether two runtimes are close enough to swap one into the other mid-play. Unknown is a no.
    public static func sameRecordingAs(_ candidateSec: Int?, _ playingSec: Int?) -> Bool {
        guard let candidateSec, let playingSec else { return false }
        return Double(abs(candidateSec - playingSec)) <= upgradeDriftSec
    }

    /// Whether a lossy candidate is worth keeping as a file over YouTube's AAC: it must beat the top
    /// of YouTube's ladder. An unstated bitrate is a no — a download names its file before the
    /// first byte lands.
    public static func beatsYouTubeAac(_ candidate: StreamFormat) -> Bool {
        (candidate.kbps ?? 0) > youTubeBestAacKbps
    }

    /// Unknown is not lossy: a source that states neither a codec nor a bitrate has declined to
    /// describe the stream. A stated bitrate is different — nothing states a bitrate for a FLAC.
    static func statesNothingLossy(_ format: StreamFormat) -> Bool {
        format.isLossless == nil && format.kbps == nil
    }

    /// The sources ranked above `configId`; one not in `active` ranks last.
    static func rankedAbove(_ configId: String, _ active: [MusicSource]) -> [MusicSource] {
        let index = active.firstIndex { $0.configId == configId } ?? active.count
        return Array(active.prefix(index))
    }

    // MARK: Constants

    /// Answers per query worth weighing: the matcher scores the whole list, so the album cut below
    /// three covers and a sped-up edit is still in reach.
    static let matchCandidates = 15
    /// Matching rows worth actually opening (each is a round trip).
    static let streamAttempts = 3
    /// How far a studio replacement's runtime may sit from the playing track's (3.5 s covers
    /// YouTube Official Audio trailing silence against album lossless masters).
    static let upgradeDriftSec: Double = 3.5
    /// Tighter drift cap (2.0 s) retained for Live / Remix / Extended variants.
    static let strictVersionUpgradeDriftSec: Double = 2.0
    /// How far a copy's stated length may sit from a song row's and still start it. Measured against
    /// the add-ons on 222 tracks: 3 s turned away right masters with no nearer copy, and 4 s turned
    /// away a 3:30 row whose add-on copies run 3:25. The other versions 5 s off sit on rows with a nearer copy the matcher prefers;
    /// from 6 s up what comes in is mostly tributes, covers and other versions.
    static let startDriftSec = 5
    /// How close two runtimes have to be to be the same cut of a song.
    static let sameRecordingSec: Double = 3.5
    /// The top of YouTube's AAC ladder (itag 141 at 256 kbps signed in).
    static let youTubeBestAacKbps = 256
    /// Sized off the two rates this decides between: YouTube around 160, a lossy module tier 320.
    static let upgradeMinGainKbps = 96
    /// How long answers arriving just after the first usable one still count as "together".
    static let coalesceWindow: TimeInterval = 0.03
    /// How long the second look waits on the other sources once it has a copy worth swapping: room
    /// for a slow catalogue's better answer, not for a dead one's timeouts. A lossy win that wasn't
    /// the lossless asked for gets a second pass, which finds a slower source's answer cached.
    static let upgradePatience: TimeInterval = 10
    /// The range ``firstBytesArrive(_:)`` asks for. Only its first byte is waited for; the rest is
    /// there so a server that only answers ranges a player would ask for answers this one too.
    static let firstBytesRange = 16 * 1_024
    /// How long ``firstBytesArrive(_:)`` waits for that first byte on initial playback / direct
    /// source stream (tightened to 5s with automatic fresh-socket retry instead of stalling).
    static let firstBytesTimeout: TimeInterval = 5.0
    /// Tight first-bytes verification for upgrades (6s + 1 fresh-socket retry instead of 20s hang).
    static let upgradeFirstBytesTimeout: TimeInterval = 6.0
    /// Direct 1-step `/stream/<externalTrackID>` timeout for Layer-1 persistent matches.
    static let persistentMatchStreamTimeout: TimeInterval = 7.0
    /// How long a ``StreamRequest/waitsForSources`` track holds YouTube's ready stream for a ranked
    /// source, counted from when YouTube's stream is ready. Past it YouTube plays and the upgrade
    /// takes over, so a slow catalogue costs a wait, never a stall.
    static let directSourceWait: TimeInterval = 12
    /// How long a look ahead in Queue only waits for the ranked sources (both their search and
    /// holding YouTube's stream for them): a track ahead isn't playing, so the wait costs nothing
    /// audible, and the track starts on their copy rather than YouTube's.
    static let aheadSourceWait: TimeInterval = 60
    /// Overall cap on a substitute lookup (tightened from 25s to 14s).
    static let substituteTimeout: TimeInterval = 14
    /// Android `Downloads.SOURCE_LOOKUP_MS`.
    static let downloadLookupTimeout: TimeInterval = 60
    /// Short cap on the lightweight `hl=en` canonical metadata lookup so it never stalls playback.
    static let canonicalMetadataTimeout: TimeInterval = 2.5
    /// Per-source timeout during concurrent lossless racing on initial playback start.
    static let perSourceStartRaceTimeout: TimeInterval = 6.5
    /// Per-source timeout during concurrent lossless upgrade racing so a stalled addon never hangs.
    static let perSourceUpgradeRaceTimeout: TimeInterval = 8.5
    /// Short retry delay on the #1 primary source after a cold-start transient glitch/timeout.
    static let primaryTransientRetryDelay: TimeInterval = 0.5
    /// Tight per-source timeout (`2.8 s`) for secondary (#2+) lossless sources so broken backups
    /// never delay upgrades; combined with a 2-strike / 15-minute circuit breaker.
    static let secondarySourceTimeout: TimeInterval = 2.8
    /// Brief preference grace window when a lower-ranked lossless source finishes before a higher-
    /// ranked healthy source, balancing user source order with fast lossless upgrades.
    static let preferenceGraceWindow: TimeInterval = 1.2
    /// Per-source timeout for the interactive manual lossless version picker search (fast cap so
    /// one slow or offline addon never stalls the sheet).
    static let candidateSearchTimeout: TimeInterval = 4.5
    /// Timeout for fetching a user-selected candidate's stream URL on demand.
    static let candidateStreamTimeout: TimeInterval = 10
}
