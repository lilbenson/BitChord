import AudioCache
import AVFoundation
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import Sources

// Ports the session side of the quality upgrade in PlaybackService.kt (`lookForBetterCopy`,
// `swapPointFor`, `auditionUpgrade`, `watchUpgrade`, `upgradeQualityNow`): a track that started
// on less than was asked for — YouTube's AAC because the lossless source was still searching —
// gets the question asked again while it plays, and swaps to the better copy if one turns up.

/// Where the playing track's quality upgrade stands, for the Now Playing badge.
struct QualityUpgradeStatus: Hashable {
    enum Phase: Hashable {
        /// A better copy is being looked for ("Upgrading quality").
        case searching
        /// One was found and is being opened silently before the audio is touched.
        case proving(StreamFormat)
        /// The better copy has been handed to the engine and is pre-buffering / crossfading in.
        case swapping(StreamFormat)
        /// The track now plays the better copy.
        case upgraded(from: StreamFormat?, to: StreamFormat)
        /// Nothing better exists (or the one found didn't hold up); the track stays as it is.
        case unavailable
    }

    var videoId: String
    var phase: Phase

    /// Whether the badge should read "Upgrading quality".
    var isUpgrading: Bool {
        switch phase {
        case .searching, .proving, .swapping: return true
        case .upgraded, .unavailable: return false
        }
    }
}

/// What a manual "Upgrade quality" press came to.
enum ManualUpgradeResult: Hashable {
    /// The second look is running.
    case searching
    /// This track's upgrade was already running; nothing changed.
    case alreadyRunning
    /// Pressed again within 30 s of the last accepted press.
    case coolingDown(remainingMs: Int64)
    /// Nothing outranks YouTube to search: the caller reopens the track instead.
    case nothingToSearch
}

/// Thread-safe, strictly ephemeral single-track lossless override.
/// Never touches global Wi-Fi / Cellular settings in ``AppSettings`` and is cleared immediately on
/// any track change, playback completion, stop, or revert.
final class SingleTrackLosslessOverride: @unchecked Sendable {
    private let lock = NSLock()
    private var _videoId: String?

    var videoId: String? {
        lock.withLock { _videoId }
    }

    func activate(for videoId: String) {
        lock.withLock { _videoId = videoId }
    }

    func clear() {
        lock.withLock { _videoId = nil }
    }

    func matches(_ videoId: String?) -> Bool {
        guard let videoId, !videoId.isEmpty else { return false }
        return lock.withLock { _videoId == videoId }
    }
}

/// Sources' `upgradeFor` behind PlaybackPolicy's search protocol.
///
/// `upgradeFor` applies its own worth-swapping bar against the floor the policy hands over (as
/// Android's `lookAgain` passes `waiting.playing`), and the policy's own verdict is applied to the
/// answer as well.
final class SourceUpgradeSearch: QualityUpgradeSearching, @unchecked Sendable {
    private let resolver: SourceResolver
    private let registry: SourceRegistry
    private let request: @Sendable () -> StreamRequest
    private let singleTrackOverride: SingleTrackLosslessOverride?
    private let videoIdLock = NSLock()
    private var videoIds: [String: String] = [:]

    init(
        resolver: SourceResolver,
        registry: SourceRegistry,
        request: @escaping @Sendable () -> StreamRequest,
        singleTrackOverride: SingleTrackLosslessOverride? = nil
    ) {
        self.resolver = resolver
        self.registry = registry
        self.request = request
        self.singleTrackOverride = singleTrackOverride
    }

    func noteVideoId(_ videoId: String, title: String, artist: String) {
        let key = "\(title)\u{1F}\(artist)"
        videoIdLock.withLock {
            if videoIds.count > 64 { videoIds.removeAll() }
            videoIds[key] = videoId
        }
    }

    func clearCompletedAnswers() async {
        await registry.clearCompletedTrackCalls()
    }

    /// Cancels any hung in-flight addon calls on active sources so explicit retries open fresh sockets.
    func clearAllAnswers() async {
        for source in registry.active() {
            await source.clearAllTrackCalls()
        }
    }

    /// Lightweight background pre-resolution for the next track in queue (Layer-1 match + URL warm).
    func preResolveNextTrack(_ song: Song) async {
        let activeRequest = request()
        guard activeRequest.tier == .lossless else { return }
        let target = TrackMatcher.targetOf(song)
        await resolver.preResolveMatchForNextTrack(target, request: activeRequest)
    }

    private func effectiveRequest(for videoId: String? = nil) -> StreamRequest {
        if let singleTrackOverride {
            if let videoId {
                if singleTrackOverride.matches(videoId) {
                    return .playback(.lossless, directSource: .off)
                }
            } else if singleTrackOverride.videoId != nil {
                return .playback(.lossless, directSource: .off)
            }
        }
        return request()
    }

    var canSubstituteForYouTube: Bool { resolver.canSubstituteForYouTube(effectiveRequest()) }

    /// The sources' lookup for `videoId` that lost the start's race to YouTube and is still running:
    /// the second look takes its answer before searching again (Android `DirectSourceGate.startedOnYouTube`).
    func lookupStillRunning(for videoId: String) -> Task<ResolvedStream?, Never>? {
        resolver.takeStillLooking(videoId)
    }

    func findUpgrade(
        for target: QualityUpgrade.Target,
        playing format: StreamFormat?,
        excluding servedBy: String?,
        isWorthSwapping: @escaping @Sendable (ResolvedStream) -> Bool
    ) async throws -> ResolvedStream? {
        let key = "\(target.title)\u{1F}\(target.artist)"
        let videoId = videoIdLock.withLock { videoIds[key] }
        let matcherTarget = TrackMatcher.Target(
            target.title,
            target.artist,
            durationSec: target.durationSec,
            album: target.album,
            isExplicit: target.isExplicit,
            isVideo: target.isVideo,
            videoId: videoId
        )
        let activeRequest = effectiveRequest(for: videoId)
        guard let found = try await resolver.upgradeFor(matcherTarget, playing: format, servedBy: servedBy, request: activeRequest) else { return nil }
        return isWorthSwapping(found) ? found : nil
    }
}

/// Runs the second look for the playing track and swaps the better copy in.
///
/// One upgrade per play, plus at most one lossless follow-up after a lossy win (JioSaavn's 320
/// first, then the slower FLAC): the rendition tags are `hifi`, then `hifi-2`, and nothing after.
/// Before a note of the playing stream is touched the found copy is opened silently and its length
/// checked against the one playing (the listener's upgrade-length slack); after the swap the new
/// copy is watched the same way and the old one put back if it disagrees.
@MainActor
@Observable
final class QualityUpgradeController {
    /// The playing track's upgrade, or nil when none was ever in question.
    private(set) var status: QualityUpgradeStatus?
    /// Ephemeral one-track lossless override (`videoId`) set when the user explicitly taps
    /// "Upgrade to Lossless" on a single track (e.g. while Cellular is set to High/Medium).
    /// Cleared immediately on any track switch, stop, revert, or queue end.
    private(set) var singleTrackLosslessOverrideID: String?

    @ObservationIgnored let upgrade: QualityUpgrade
    @ObservationIgnored private let singleTrackOverride: SingleTrackLosslessOverride
    @ObservationIgnored weak var player: PlayerController?
    @ObservationIgnored private let search: SourceUpgradeSearch?
    @ObservationIgnored private let nerdStats: NerdStats
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let isPinned: (String) -> Bool
    /// Opens a stream silently and answers its length in seconds, or nil if it wouldn't open.
    @ObservationIgnored private let prove: @MainActor (Song, ResolvedStream, String) async -> TimeInterval?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var jobVideoId: String?
    /// The copy the running look has in hand and hasn't swapped in yet, so a lowered ceiling can
    /// tell one it still allows from one it doesn't (``follow(_:)``).
    @ObservationIgnored private var candidate: ResolvedStream?
    /// The ceiling ``follow(_:)`` last saw.
    @ObservationIgnored private var ceilingInForce: AudioQuality?
    /// Weak reference to the live quality ceiling so playback transport commands can trigger an
    /// immediate active network path refresh (Play / Resume / Previous / Next / Replay).
    @ObservationIgnored private weak var ceiling: PlaybackQualityCeiling?
    /// Reads the ceiling again at every change of connection.
    @ObservationIgnored private var connectionWatch: Task<Void, Never>?
    /// The least of the track left for a swap to go ahead; see ``roomToSwap(length:)``.
    @ObservationIgnored private let minRemaining: TimeInterval
    @ObservationIgnored private let proofClock: ProofClock
    /// The monotonic clock the manual throttle counts in.
    @ObservationIgnored private let nowMs: () -> Int64
    /// Monotonic suffix for manual lossless version swaps so each pick opens under a fresh cache key.
    @ObservationIgnored private var manualSwapCounter = 0
    /// Video IDs whose initial stream resolved while the quality ceiling was non-lossless (e.g.
    /// Cellular High/Medium), so switching to Wi-Fi later knows they never got a lossless race.
    @ObservationIgnored private var startedUnderNonLosslessCeiling: Set<String> = []
    /// Lightweight background pre-resolution task for the next upcoming track in the queue.
    @ObservationIgnored private var nextTrackPreresolveTask: Task<Void, Never>?
    /// Track `videoId` for which next-track pre-resolution has already been scheduled this play.
    @ObservationIgnored private var nextTrackPreresolvedForVideoId: String?
    /// Delayed Layer-2 background file cache task: starts only after the audio pipeline has
    /// confirmed lossless playback and played stably for ≥ 2.5 s so it never competes with hot-swap.
    @ObservationIgnored private var losslessFileCacheTask: Task<Void, Never>?

    /// How long the current track must play stably before pre-resolving the next queued track.
    static let nextTrackPreresolveDelaySeconds: TimeInterval = 4.0
    /// How long confirmed lossless playback must run stably before starting Layer-2 disk download.
    static let losslessFileCacheDelaySeconds: TimeInterval = 2.5

    /// How long a proof may take before the upgrade is let go (tightened to 9 s so a stalled
    /// server fails fast instead of hanging upgrades).
    static let proveTimeout: Duration = .seconds(9)
    /// How often a proof past ``proveTimeout`` looks at how much of its copy has arrived.
    static let proveCheck: Duration = .seconds(1)
    /// How long a proof past ``proveTimeout`` goes on with nothing new arriving before failing fast.
    static let proveStall: Duration = .seconds(6)
    /// The longest any proof runs, however its copy is arriving.
    static let proveCeiling: Duration = .seconds(25)

    /// The proof's clock: ``proveTimeout``, ``proveCheck``, ``proveStall`` and ``proveCeiling``. A test
    /// runs the same rules on a shorter one rather than waiting out real minutes.
    struct ProofClock: Sendable {
        var timeout: Duration
        var check: Duration
        var stall: Duration
        var ceiling: Duration
    }
    static let standardProof = ProofClock(timeout: proveTimeout, check: proveCheck, stall: proveStall, ceiling: proveCeiling)
    /// How much of the track must be left for a swap to be worth its fetch (Android
    /// `UPGRADE_MIN_REMAINING_MS`).
    static let minRemaining: TimeInterval = 20
    /// How long a swap can hold the standby deck: the engine's crossover deadline (12 s) and a margin.
    /// A crossfade or Automix due meanwhile is held back by the engine, so it has to start after.
    static let swapHold: TimeInterval = 14
    /// How long a resolved row's second look waits for the decoder's length before it searches with
    /// the catalogue's: an ordinary start reports within it, a slow one doesn't hold the search.
    static let decoderGrace: Duration = .seconds(1.2)
    /// The longest anything waits for the decoder's length: a cached row's adoption, and the proof.
    static let decoderWait: Duration = .seconds(10)
    /// How long the swapped-in copy has to report a length that agrees (Android `UPGRADE_PROVE_MS`).
    static let watchTimeout: Duration = .seconds(6)
    /// Minimum continuous playback duration before automatically launching lossless plugin lookups
    /// and background pre-buffering: short enough (0.8 s) to upgrade quickly while still filtering
    /// rapid track skips via `playbackGeneration`.
    static let losslessUpgradeCooldown: TimeInterval = 0.8
    /// How long the engine's crossover + fallback cut-over may take to land (8 s crossover + 2 s cut).
    static let swapTimeout: Duration = .seconds(10)
    /// The longest a swap waits on a crossfade in flight (Android `UPGRADE_CROSSFADE_WAIT_TIMEOUT_MS`):
    /// well past any transition the engine plans, so it only ever binds on something stuck.
    static let crossfadeWait: Duration = .seconds(20)
    /// How often the wait looks at whether the crossfade has ended (Android `UPGRADE_CROSSFADE_POLL_MS`).
    static let crossfadePoll: Duration = .milliseconds(250)
    /// How long a crossfade must have been over before a swap may cut into the track it handed to
    /// (Android `UPGRADE_AFTER_CROSSFADE_MS`): the mix lands, then the music doesn't stop for the swap.
    static let afterCrossfade: TimeInterval = 5

    /// Whether a crossfade is in flight, and how long ago the last one ended.
    struct CrossfadeReading: Equatable {
        var isRunning: Bool
        var sinceEnded: TimeInterval?
    }

    init(
        upgrade: QualityUpgrade,
        search: SourceUpgradeSearch? = nil,
        singleTrackOverride: SingleTrackLosslessOverride = SingleTrackLosslessOverride(),
        nerdStats: NerdStats = .shared,
        settings: AppSettings,
        isPinned: @escaping (String) -> Bool = { OriginalVersion.shared.isPinned($0) },
        nowMs: @escaping () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
        minRemaining: TimeInterval = QualityUpgradeController.minRemaining,
        proofClock: ProofClock = QualityUpgradeController.standardProof,
        prove: (@MainActor (Song, ResolvedStream, String) async -> TimeInterval?)? = nil,
        crossfade: (@MainActor () -> CrossfadeReading)? = nil
    ) {
        self.upgrade = upgrade
        self.search = search
        self.singleTrackOverride = singleTrackOverride
        self.nerdStats = nerdStats
        self.settings = settings
        self.isPinned = isPinned
        self.nowMs = nowMs
        self.minRemaining = minRemaining
        self.proofClock = proofClock
        self.prove = prove ?? { _, _, _ in nil }
        if prove == nil { usesDefaultProof = true }
        self.crossfadeOverride = crossfade
    }

    /// Stands in for the engine's crossfade state, for a test that cannot run a real blend.
    @ObservationIgnored private let crossfadeOverride: (@MainActor () -> CrossfadeReading)?

    @ObservationIgnored private var usesDefaultProof = false

    // MARK: Player hooks

    /// The playing row's stream resolved. A stream that came back below the request (a ranked
    /// source was still searching when YouTube answered) makes the track a candidate.
    func streamResolved(_ stream: ResolvedStream, for song: Song) {
        // A copy the row was forced onto (an upgrade landing) is not the row resolving afresh.
        guard player?.sources.forcedStream(for: song) == nil else { return }
        if let ceiling, ceiling.effectiveQuality != .lossless, !song.isVideo {
            if startedUnderNonLosslessCeiling.count > 64 { startedUnderNonLosslessCeiling.removeAll() }
            startedUnderNonLosslessCeiling.insert(song.videoId)
        } else {
            startedUnderNonLosslessCeiling.remove(song.videoId)
        }
        guard stream.belowRequest, !song.isVideo, !isPinned(song.videoId) else {
            // A fresh copy that already meets the request settles whatever an earlier visit left
            // open (``setAside(_:)`` keeps it), so no stale second look cuts into a track that
            // needs none.
            forget(song)
            if !song.isVideo, stream.format.isLossless == true || stream.format.isDolbyAtmos {
                confirmPipelineLosslessActive(for: song, stream: stream)
                if !stream.url.isFileURL {
                    scheduleDelayedLosslessFileCache(for: song, stream: stream)
                }
                scheduleNextTrackPreresolve(for: song)
            } else if !song.isVideo {
                ManualLosslessMappingStore.shared.clearActive(videoId: song.videoId)
            }
            return
        }
        let target = QualityUpgrade.Target(song: song)
        // The lookup that lost the race is waited on rather than repeated: its answer is the copy
        // that would have played had it been quicker. A press still searches afresh.
        let inFlight = search?.lookupStillRunning(for: song.videoId)
        guard upgrade.settledForLess(song.videoId, target: target, inFlight: inFlight, playing: stream.format,
                                     servedBy: stream.sourceConfigId) else { return }
        start(for: song, playing: stream.format, generation: 1)
    }

    func activateSingleTrackLossless(for videoId: String) {
        singleTrackLosslessOverrideID = videoId
        singleTrackOverride.activate(for: videoId)
    }

    func clearSingleTrackLosslessOverride() {
        if singleTrackLosslessOverrideID != nil {
            singleTrackLosslessOverrideID = nil
        }
        singleTrackOverride.clear()
    }

    func didRevertToOriginal(_ song: Song) {
        ManualLosslessMappingStore.shared.clearActive(videoId: song.videoId)
        forget(song)
    }

    /// Saves a permanent manual lossless mapping for `song` and, if `song` is currently loaded,
    /// seamlessly switches to `stream` at the current playback position without restarting from 0.
    func applyManualLosslessStream(_ stream: ResolvedStream, for song: Song, selected: LosslessCandidate) {
        let previousFormat: StreamFormat? = player?.currentStream?.format
        if jobVideoId == song.videoId {
            job?.cancel()
            job = nil
            jobVideoId = nil
            candidate = nil
        }
        OriginalVersion.shared.unpin(song.videoId)
        upgrade.forget(song.videoId)
        upgrade.force(song.videoId, stream: stream)

        let formatLabel: String = LosslessCandidate.formatSpecLabel(from: stream.format)
        let mapping = ManualLosslessMapping(
            videoId: song.videoId,
            sourceConfigId: selected.sourceConfigId,
            sourceDisplayName: selected.sourceDisplayName,
            trackId: selected.trackId,
            title: selected.title,
            artist: selected.artist,
            albumName: selected.albumName,
            durationText: selected.durationText,
            formatLabel: formatLabel
        )
        ManualLosslessMappingStore.shared.set(mapping)
        LosslessAudioFileCache.shared.remove(videoId: song.videoId)
        nerdStats.onLosslessRaceEnd(song.videoId)

        guard let player else { return }
        player.sources.streamChoice.allowSubstitutes(for: song.videoId)
        player.sources.streamChoice.forget(song.videoId)
        player.sources.invalidateReadAhead()

        let sources = player.sources
        let videoId: String = song.videoId
        let isCurrent: Bool = player.currentSong?.videoId == videoId
        guard isCurrent else {
            Task {
                await sources.discardUpgradeRenditions(for: videoId, keepingTag: nil)
            }
            return
        }

        activateSingleTrackLossless(for: videoId)
        ManualLosslessMappingStore.shared.recordCandidate(
            videoId: videoId,
            sourceConfigId: selected.sourceConfigId,
            trackId: selected.trackId
        )
        manualSwapCounter += 1
        let tag: String = "hifi-m\(manualSwapCounter)"
        status = QualityUpgradeStatus(videoId: videoId, phase: .swapping(stream.format))
        player.reopenCurrent(onRendition: tag, stream: stream)
        let expectedItemID: String = sources.engineItemID(for: song)
        let newFormat: StreamFormat = stream.format
        jobVideoId = videoId
        job = Task { @MainActor [weak self] in
            let deadline: ContinuousClock.Instant = ContinuousClock.now + .seconds(12)
            var landed = false
            while ContinuousClock.now < deadline, !Task.isCancelled {
                guard let self, let currentPlayer = self.player, currentPlayer.currentSong?.videoId == videoId else { return }
                if currentPlayer.engine.currentItem?.id == expectedItemID && !currentPlayer.engine.isSwappingCurrent {
                    landed = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self else { return }
            if self.jobVideoId == videoId {
                self.jobVideoId = nil
                self.job = nil
            }
            if landed, self.player?.currentSong?.videoId == videoId {
                ManualLosslessMappingStore.shared.recordActive(
                    videoId: videoId,
                    sourceConfigId: selected.sourceConfigId,
                    trackId: selected.trackId
                )
                if self.status?.videoId == videoId {
                    self.status = QualityUpgradeStatus(videoId: videoId, phase: .upgraded(from: previousFormat, to: newFormat))
                }
                if !stream.url.isFileURL, (newFormat.isLossless == true || newFormat.isDolbyAtmos) {
                    self.scheduleDelayedLosslessFileCache(
                        for: song,
                        stream: stream,
                        sourceDisplayName: selected.sourceDisplayName
                    )
                }
                self.scheduleNextTrackPreresolve(for: song)
                await sources.discardUpgradeRenditions(for: videoId, keepingTag: tag)
            } else {
                ManualLosslessMappingStore.shared.clearActive(videoId: videoId)
                if self.status?.videoId == videoId {
                    self.status = QualityUpgradeStatus(videoId: videoId, phase: .unavailable)
                }
            }
        }
    }

    /// Removes the permanent manual lossless mapping for `song`, discards cached override copies,
    /// and re-resolves via automatic matching at the current playback position if `song` is active.
    func restoreAutomaticLossless(for song: Song) {
        let videoId: String = song.videoId
        ManualLosslessMappingStore.shared.remove(for: videoId)
        ManualLosslessMappingStore.shared.clearActive(videoId: videoId)
        PersistentLosslessMatchStore.shared.invalidate(for: TrackMatcher.targetOf(song))
        LosslessAudioFileCache.shared.remove(videoId: videoId)
        OriginalVersion.shared.unpin(videoId)
        forget(song)

        guard let player else { return }
        player.sources.streamChoice.allowSubstitutes(for: videoId)
        player.sources.streamChoice.forget(videoId)
        player.sources.invalidateReadAhead()

        let sources = player.sources
        let isCurrent: Bool = player.currentSong?.videoId == videoId
        guard isCurrent else {
            Task {
                await sources.discardUpgradeRenditions(for: videoId, keepingTag: nil)
            }
            return
        }

        if status?.videoId == videoId { status = nil }
        _ = refreshNetworkNow(reason: "restore-auto")
        manualSwapCounter += 1
        let tag: String = "auto-\(manualSwapCounter)"
        player.reopenCurrent(onRendition: tag, stream: nil)
        Task { @MainActor [weak self] in
            await sources.discardUpgradeRenditions(for: videoId, keepingTag: nil)
            guard let self, self.player?.currentSong?.videoId == videoId else { return }
            self.recheckNetworkAndUpgradeIfEligible(reason: "restore-auto", isReplay: true)
        }
    }

    /// A new track (or a repeat) started: the previous one's search is abandoned, any ephemeral
    /// single-track lossless override for a different track is cleared immediately, and a fresh
    /// play of this one may be looked at again.
    func trackStarted(_ song: Song, previous: Song?) {
        if let previous, previous.videoId != song.videoId {
            setAside(previous)
        }
        cancelNextTrackPreresolve()
        cancelDelayedLosslessFileCache()
        if let player, !PlayerQuality.isCurrentlyLossless(player: player) {
            ManualLosslessMappingStore.shared.clearActive(videoId: song.videoId)
        }
        if singleTrackLosslessOverrideID != nil && singleTrackLosslessOverrideID != song.videoId {
            clearSingleTrackLosslessOverride()
        }
        upgrade.onPlaybackStarted(song.videoId, rendition: player?.sources.renditionTag(for: song))
        if status?.videoId != song.videoId { status = nil }
    }

    /// Offers the playing track a second look if it is eligible — Android's `lookForBetterCopy`.
    ///
    /// A track served straight from the disk cache never reaches the resolver, so nothing has marked
    /// it for a second look: it plays because the bytes were already on disk, and the second look
    /// would otherwise only ever happen for a track that was resolved. This is that path, run from
    /// the three moments Android ran it from — track start, playback start, and the progress sample
    /// (five seconds there; every engine checkpoint here) as the backstop for a row that was not
    /// eligible yet when its track became current.
    ///
    /// Cheap and idempotent on purpose: the pending test comes first, a job already hunting this
    /// track is left alone, and the cached-track decision does not touch the cache at all — only the
    /// job that follows, once the decoder has reported the item, does.
    func lookForBetterCopy() {
        guard let player, let song = player.currentSong else { return }
        if job != nil, jobVideoId == song.videoId { return }
        // Nothing found now could be swapped in: the question waits for a replay, rather than
        // being searched for, or a shelved copy proved and shelved again, at every checkpoint.
        guard roomToSwap(length: player.engine.duration) else { return }
        // Back on a row whose better copy was found on an earlier visit: the row plays its ordinary
        // copy again, and the shelved one is proved back in rather than searched for.
        let returning = player.sources.renditionTag(for: song) == nil && !isPinned(song.videoId)
            && upgrade.shelved(song.videoId) != nil
        let alreadyPending = returning || upgrade.isPending(song.videoId)
        if !alreadyPending {
            // Only a YouTube-origin stream row served from the cache is a candidate (Android: a
            // `watch` URI). A source's own catalogue row, a file on this device and a download all
            // have somewhere else to play from, and a download was excluded by hand on Android too.
            //
            // Only a YouTube-origin stream row served whole from the disk cache is a candidate
            // (Android: a `watch` URI). A row the resolver answered, a source's own catalogue row,
            // a file on this device and a download all have somewhere else to play from; a download
            // was excluded by hand on Android too.
            guard player.sources.playingFromCache(for: song.videoId),
                  player.sources.playingCacheKey(for: song.videoId)?.rendition != "hifi-2",
                  SourceRegistry.parseTrackKey(song.videoId) == nil,
                  PlaybackSourceFactory.localFileURL(of: song) == nil,
                  player.sources.savedFile(song) == nil,
                  upgrade.couldStillUpgrade(song.videoId, uri: playbackURI(for: song)) else { return }
        }
        start(for: song, playing: alreadyPending ? player.currentStream?.format : nil,
              generation: generation(for: song), adoptCached: !alreadyPending)
    }

    private func generation(for song: Song) -> Int {
        // A shelved copy goes back into the slot it already fills: read from there, it costs
        // no download, where "the slot not playing" fetched all of it again into the other one.
        if let shelved = upgrade.shelved(song.videoId), let slot = player?.sources.upgradeSlot(holding: shelved, for: song) {
            return slot.rendition == "hifi-2" ? 2 : 1
        }
        return Self.generation(playing: player?.sources.renditionTag(for: song) ?? player?.sources.playingCacheKey(for: song.videoId)?.rendition)
    }

    /// The upgrade slot the row is not playing from, so a copy is never written into the entry being
    /// played: `hifi-2` (2) while it plays `hifi` — swapped in, or picked whole off the disk at its
    /// start — and `hifi` (1) otherwise, `hifi-2` included.
    nonisolated static func generation(playing tag: String?) -> Int {
        tag == "hifi" ? 2 : 1
    }

    /// The `bitchord://` URI the playing row stands for, in the terms ``QualityUpgrade`` reads:
    /// Android's media-item URI minus its resolver. The video id and the music-video flag come from
    /// ``PlaybackURI/forStreaming(_:pinnedToOriginal:)``; the upgrade marker is added for a row that
    /// is already on an upgraded rendition, which is what makes `couldStillUpgrade` refuse it.
    private func playbackURI(for song: Song) -> String {
        var uri = PlaybackURI.forStreaming(song, pinnedToOriginal: isPinned(song.videoId))
        if PlaybackURI.queryValue(PlaybackURI.renditionParameter, in: uri) == nil,
           let tag = player?.sources.renditionTag(for: song), tag.hasPrefix("hifi") {
            uri += "&\(PlaybackURI.renditionParameter)=\(tag)"
        }
        return uri
    }

    /// The queue moved off `song`: its search stops, but what it learned is kept for a return
    /// visit (``QualityUpgrade/setAside(_:)``) — the question still open, or the better copy it
    /// swapped in, shelved. A return to a row whose opened audio the engine still holds resolves
    /// nothing, so without this the row came back on its old copy for good.
    private func setAside(_ song: Song) {
        cancelNextTrackPreresolve()
        cancelDelayedLosslessFileCache()
        if singleTrackLosslessOverrideID == song.videoId {
            clearSingleTrackLosslessOverride()
        }
        if jobVideoId == song.videoId {
            job?.cancel()
            job = nil
            jobVideoId = nil
            candidate = nil
        }
        if let sources = player?.sources, sources.renditionTag(for: song)?.hasPrefix("hifi") == true,
           let upgraded = sources.forcedStream(for: song) {
            upgrade.shelve(song.videoId, stream: upgraded)
        }
        upgrade.setAside(song.videoId)
        if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
    }

    /// Stops anything running for `song` (it stopped playing, or the listener pinned it).
    func forget(_ song: Song) {
        cancelNextTrackPreresolve()
        cancelDelayedLosslessFileCache()
        if singleTrackLosslessOverrideID == song.videoId {
            clearSingleTrackLosslessOverride()
        }
        if jobVideoId == song.videoId {
            job?.cancel()
            job = nil
            jobVideoId = nil
            candidate = nil
        }
        upgrade.forget(song.videoId)
        if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
    }

    /// Immediately cancels any in-flight lossless upgrade lookup (called on rapid track skips so
    /// obsolete network/plugin queries never finish or touch player state).
    func cancelActiveUpgrade() {
        cancelNextTrackPreresolve()
        cancelDelayedLosslessFileCache()
        if let activeJob = job {
            activeJob.cancel()
            job = nil
        }
        if let activeId = jobVideoId {
            upgrade.setAside(activeId)
            jobVideoId = nil
            candidate = nil
        }
        if status?.isUpgrading == true {
            status = nil
        }
    }

    /// Ephemeral one-track lossless upgrade requested from the song action menu (works even when
    /// the current network ceiling is non-lossless, e.g. Cellular set to High/Medium, without ever
    /// modifying the user's saved Wi-Fi or Cellular quality settings).
    func requestSingleTrackLossless(for song: Song, playing: ResolvedStream?) -> ManualUpgradeResult {
        guard !song.isVideo else { return .nothingToSearch }
        if jobVideoId == song.videoId { return .alreadyRunning }
        activateSingleTrackLossless(for: song.videoId)
        player?.sources.streamChoice.forget(song.videoId)
        switch upgrade.requestByHand(song.videoId, nowMs: nowMs(), upgradeRunning: jobVideoId == song.videoId) {
        case .alreadyRunning:
            return .alreadyRunning
        case .coolingDown(let remaining):
            clearSingleTrackLosslessOverride()
            return .coolingDown(remainingMs: remaining)
        case .accepted:
            break
        }
        let target = QualityUpgrade.Target(song: song)
        guard upgrade.settledForLess(song.videoId, target: target, playing: playing?.format, servedBy: playing?.sourceConfigId) else {
            clearSingleTrackLosslessOverride()
            return .nothingToSearch
        }
        start(for: song, playing: playing?.format, generation: generation(for: song), adoptCached: false, afresh: true)
        return .searching
    }

    /// "Upgrade quality" pressed (Android `upgradeQualityNow`).
    func requestByHand(for song: Song, playing: ResolvedStream?) -> ManualUpgradeResult {
        switch upgrade.requestByHand(song.videoId, nowMs: nowMs(), upgradeRunning: jobVideoId == song.videoId) {
        case .alreadyRunning: return .alreadyRunning
        case .coolingDown(let remaining): return .coolingDown(remainingMs: remaining)
        case .accepted: break
        }
        // A row played whole off the disk resolved nothing to measure it by: it is adopted as the
        // automatic look adopts it, its floor measured off the decoder and the entry (Android's press
        // runs `lookForBetterCopy`, and so `adoptCachedTrack`). With no floor only lossless passed.
        if playing == nil, !song.isVideo, player?.sources.playingFromCache(for: song.videoId) == true,
           upgrade.couldStillUpgrade(song.videoId, uri: playbackURI(for: song)) {
            start(for: song, playing: nil, generation: generation(for: song), adoptCached: true, afresh: true)
            return .searching
        }
        let target = QualityUpgrade.Target(song: song)
        guard !song.isVideo, upgrade.settledForLess(song.videoId, target: target, playing: playing?.format, servedBy: playing?.sourceConfigId) else {
            return .nothingToSearch
        }
        start(for: song, playing: playing?.format, generation: generation(for: song), afresh: true)
        return .searching
    }

    // MARK: The ceiling

    /// Follows the ceiling in force (Settings, or the connection it is read on) and lets go of what a
    /// lowered one no longer pays for (Android's settings observer calling `onCeilingLowered`).
    func follow(_ ceiling: PlaybackQualityCeiling) {
        self.ceiling = ceiling
        // The connection through its provider's own updates: observing `effectiveQuality` sees a
        // change of network only when the provider is itself observable.
        connectionWatch?.cancel()
        connectionWatch = Task { @MainActor [weak self] in
            for await _ in ceiling.networkUpdates() {
                guard let self else { return }
                self.ceilingRead(ceiling.effectiveQuality)
            }
        }
        observe(ceiling)
    }

    /// The two settings, through observation.
    private func observe(_ ceiling: PlaybackQualityCeiling) {
        let quality = withObservationTracking { ceiling.effectiveQuality } onChange: { [weak self, weak ceiling] in
            // onChange fires before the new value lands; it is read once it has.
            Task { @MainActor in
                guard let self, let ceiling else { return }
                self.observe(ceiling)
            }
        }
        ceilingRead(quality)
    }

    /// Actively refreshes the live network path before starting or skipping playback so stream
    /// resolution and read-ahead immediately observe the latest Wi-Fi / Cellular state.
    @discardableResult
    func refreshNetworkNow(reason: String = "transport") -> NetworkStatus? {
        guard let ceiling else { return nil }
        let netStatus: NetworkStatus = ceiling.refreshNetwork()
        let effective: AudioQuality = ceiling.effectiveQuality
        ceilingRead(effective)
        TrackLog.d("PlaybackPolicy", "active network refresh (\(reason)): \(netStatus.interface?.rawValue ?? "offline"), ceiling=\(effective)",
                   about: player?.currentSong?.videoId)
        return netStatus
    }

    /// Actively re-checks the live network path on Play / Resume / Replay.
    /// - Confirmed Wi-Fi (or wired) with Wi-Fi quality set to Lossless: triggers a background
    ///   lossless upgrade when the track previously started under a non-lossless ceiling, is
    ///   replaying, or just experienced a ceiling rise — without cancelling or duplicating an
    ///   already-running search or overriding an already-settled Wi-Fi lookup.
    /// - Confirmed Cellular (metered): strictly maintains the cellular quality setting without
    ///   auto-upgrading (manual single-track lossless overrides remain respected for that track).
    func recheckNetworkAndUpgradeIfEligible(reason: String, isReplay: Bool = false) {
        guard let ceiling else { return }
        let previousQuality: AudioQuality? = ceilingInForce
        let netStatus: NetworkStatus = ceiling.refreshNetwork()
        let currentQuality: AudioQuality = ceiling.effectiveQuality
        let qualityChanged: Bool = previousQuality != nil && previousQuality != currentQuality
        ceilingRead(currentQuality)

        guard netStatus.interface == .wifi || netStatus.interface == .wired else {
            return
        }
        guard currentQuality == .lossless else { return }
        guard let player, let song = player.currentSong else { return }
        // Never interrupt a lookup or swap already running for this track.
        guard jobVideoId != song.videoId else { return }
        guard !PlayerQuality.isCurrentlyLossless(player: player) else { return }

        if isReplay {
            upgrade.onPlaybackStarted(song.videoId, rendition: nil)
            if status?.videoId == song.videoId, status?.phase == .unavailable {
                status = nil
            }
        }

        let missedLosslessEarlier: Bool = startedUnderNonLosslessCeiling.contains(song.videoId)

        // Cached track played straight off disk: let the standard `lookForBetterCopy` ->
        // `adoptCachedTrack` path measure its floor instead of forcing `adoptCached: false`.
        if player.currentStream == nil && player.sources.playingFromCache(for: song.videoId) {
            if isReplay || qualityChanged || missedLosslessEarlier {
                lookForBetterCopy()
            }
            return
        }

        // Only trigger an explicit upgrade when the track hasn't already completed a Wi-Fi race.
        let currentBelowRequest: Bool = player.currentStream?.belowRequest == true
        guard isReplay || qualityChanged || missedLosslessEarlier || currentBelowRequest else {
            return
        }
        if !isReplay, !qualityChanged, !missedLosslessEarlier,
           status?.videoId == song.videoId, status?.phase == .unavailable {
            return
        }
        attemptImmediateWiFiUpgrade(reason: reason, requireLoadedStream: true)
    }

    /// Acts on a reading of the ceiling whenever available source tiers drop (Wi-Fi -> Cellular)
    /// or rise (Cellular -> Wi-Fi / user raises ceiling to Lossless).
    private func ceilingRead(_ quality: AudioQuality) {
        defer { ceilingInForce = quality }
        guard let previous = ceilingInForce else { return }
        let lowered: Bool = SourceKind.allCases.contains { previous.permits($0) && !quality.permits($0) }
        if lowered {
            player?.sources.invalidateReadAhead()
            ceilingLowered(to: quality)
            return
        }
        let raised: Bool = SourceKind.allCases.contains { !previous.permits($0) && quality.permits($0) }
        if raised {
            player?.sources.invalidateReadAhead()
            ceilingRaised(to: quality)
        }
    }

    /// Network or quality ceiling moved up (e.g. Cellular High/Medium -> Wi-Fi Lossless): if a
    /// non-lossless track is currently playing and eligible, immediately kick off a background
    /// lossless upgrade and seamless hot-swap without waiting for the next track.
    private func ceilingRaised(to quality: AudioQuality) {
        guard quality == .lossless else { return }
        attemptImmediateWiFiUpgrade(reason: "ceiling-raised", requireLoadedStream: false)
    }

    /// Called when `AVAudioSession.routeChangeNotification` fires.
    /// - Connecting wired headphones / Bluetooth / USB / AirPlay / CarPlay immediately triggers a
    ///   seamless lossless upgrade for the currently playing track (hitting cache or plugin).
    /// - Returning to the phone's built-in speaker cancels any in-flight lossless search.
    func onAudioRouteChanged() {
        guard let player else { return }
        if AudioRouteLosslessGate.allowsLosslessForCurrentRoute {
            guard let song = player.currentSong else { return }
            let wantsLossless = (ceiling?.effectiveQuality == .lossless) || (singleTrackLosslessOverrideID == song.videoId)
            guard wantsLossless else { return }
            attemptImmediateWiFiUpgrade(reason: "external-audio-route-connected", requireLoadedStream: true)
        } else {
            if let song = player.currentSong {
                LosslessUpgradeDiagnostics.shared.noteGeneral(videoId: song.videoId, .builtInSpeaker)
            }
            var swapped = false
            if let phase = status?.phase, status?.videoId == jobVideoId {
                switch phase {
                case .swapping, .upgraded: swapped = true
                case .searching, .proving, .unavailable: break
                }
            }
            if job != nil, let id = jobVideoId, !swapped {
                nerdStats.onLosslessRaceEnd(id)
                job?.cancel()
                job = nil
                jobVideoId = nil
                candidate = nil
                if status?.videoId == id, status?.isUpgrading == true { status = nil }
            }
        }
    }

    private func attemptImmediateWiFiUpgrade(reason: String, requireLoadedStream: Bool) {
        guard AudioRouteLosslessGate.allowsLosslessForCurrentRoute else { return }
        guard let player,
              let song = player.currentSong,
              !song.isVideo,
              song.localUri == nil,
              PlaybackSourceFactory.localFileURL(of: song) == nil,
              player.sources.savedFile(song) == nil,
              player.sources.networkSource(song) == nil,
              SourceRegistry.parseTrackKey(song.videoId) == nil,
              !isPinned(song.videoId),
              !PlayerQuality.isCurrentlyLossless(player: player),
              jobVideoId != song.videoId else { return }

        if requireLoadedStream {
            let hasLoadedStream: Bool = player.currentStream != nil || player.sources.playingFromCache(for: song.videoId)
            guard hasLoadedStream else { return }
        }
        // Preserve any already-pending lookup (including an in-flight race hand-off) rather than
        // overwriting it with `inFlight: nil`.
        if upgrade.isPending(song.videoId) {
            lookForBetterCopy()
            return
        }
        // Cached-only rows without a live stream belong to `adoptCachedTrack` inside `lookForBetterCopy`.
        if player.currentStream == nil && player.sources.playingFromCache(for: song.videoId) {
            lookForBetterCopy()
            return
        }
        guard roomToSwap(length: player.engine.duration) else { return }
        let playing: StreamFormat? = player.currentStream?.format
        let servedBy: String? = player.currentStream?.sourceConfigId
        let target = QualityUpgrade.Target(song: song)
        let inFlight = search?.lookupStillRunning(for: song.videoId)
        guard upgrade.settledForLess(song.videoId, target: target, inFlight: inFlight, playing: playing, servedBy: servedBy) else { return }
        startedUnderNonLosslessCeiling.remove(song.videoId)
        TrackLog.d("PlaybackPolicy", "Wi-Fi lossless check (\(reason)): auto-upgrading '\(song.title)'", about: song.videoId)
        start(for: song, playing: playing, generation: generation(for: song), adoptCached: false, afresh: false)
    }

    /// Android `onCeilingLowered`, for the upgrade's part. Android leaves an audition running and
    /// drops it after; here a look holding a copy the ceiling now skips stops at once, so the copy
    /// isn't warmed and proved on the connection the listener just limited. A copy the ceiling still
    /// allows carries on, as does a swap that has landed, whose watch may yet put the old copy back.
    private func ceilingLowered(to quality: AudioQuality) {
        guard let player else { return }
        let playing = player.currentSong?.videoId
        TrackLog.d("PlaybackPolicy", "quality ceiling now \(quality); letting go of upgrades it no longer pays for", about: playing)
        var swapped = false
        if let phase = status?.phase, status?.videoId == jobVideoId {
            switch phase {
            case .swapping, .upgraded: swapped = true
            case .searching, .proving, .unavailable: break
            }
        }
        if job != nil, let id = jobVideoId, !(candidate.map(upgrade.permitsForPlayback) ?? swapped) {
            // Still searching, it asked sources the ceiling may no longer pay for: it is asked again
            // below, under the new one. Holding a copy, the copy is let go and its race ended.
            if candidate != nil { nerdStats.onLosslessRaceEnd(id) }
            job?.cancel()
            job = nil
            jobVideoId = nil
            candidate = nil
            if status?.videoId == id, status?.isUpgrading == true { status = nil }
        }
        upgrade.onCeilingLowered(keep: Set([playing].compactMap { $0 }), permitted: upgrade.permitsForPlayback)
        lookForBetterCopy()
    }

    /// Called on `MainActor` the moment the first enabled server-backed source wakes up during
    /// cold-start or post-update background pre-warming. If a track is already playing in AAC
    /// (having started during the 1–2 s cold window), immediately hands off and triggers its
    /// lossless upgrade without requiring the user to skip or reopen Settings.
    func onSourceWarmedUp(sourceName: String) {
        guard AudioRouteLosslessGate.allowsLosslessForCurrentRoute else { return }
        guard let player,
              let song = player.currentSong,
              !song.isVideo,
              song.localUri == nil,
              PlaybackSourceFactory.localFileURL(of: song) == nil,
              player.sources.savedFile(song) == nil,
              player.sources.networkSource(song) == nil,
              SourceRegistry.parseTrackKey(song.videoId) == nil,
              !isPinned(song.videoId),
              !PlayerQuality.isCurrentlyLossless(player: player) else { return }
        let wantsLossless = (ceiling?.effectiveQuality == .lossless) || (singleTrackLosslessOverrideID == song.videoId)
        guard wantsLossless else { return }
        // Don't interrupt an upgrade already actively searching/proving/swapping this track.
        if jobVideoId == song.videoId, job != nil { return }
        guard roomToSwap(length: player.engine.duration) else { return }

        TrackLog.i("PlaybackPolicy", "source '\(sourceName)' warmed up; handing off '\(song.title)' to lossless upgrade", about: song.videoId)
        if status?.videoId == song.videoId, status?.phase == .unavailable {
            status = nil
        }
        upgrade.onPlaybackStarted(song.videoId, rendition: nil)
        let playingFormat = player.currentStream?.format
        let servedBy = player.currentStream?.sourceConfigId
        let target = QualityUpgrade.Target(song: song)
        let adoptCached = player.currentStream == nil && player.sources.playingFromCache(for: song.videoId)
        if !adoptCached {
            guard upgrade.settledForLess(song.videoId, target: target, playing: playingFormat, servedBy: servedBy) else { return }
        }
        start(for: song, playing: playingFormat, generation: generation(for: song), adoptCached: adoptCached, afresh: true)
    }

    /// Drops stale upgrade searches when enabled sources change, and cancels any running search if
    /// no higher-ranked sources remain active.
    func sourcesChanged(canSubstitute: Bool) {
        if !canSubstitute {
            var swapped = false
            if case .upgraded? = status?.phase, status?.videoId == jobVideoId { swapped = true }
            if job != nil, let id = jobVideoId, !swapped {
                nerdStats.onLosslessRaceEnd(id)
                job?.cancel()
                job = nil
                jobVideoId = nil
                candidate = nil
                if status?.videoId == id, status?.isUpgrading == true { status = nil }
            }
            if let playing = player?.currentSong {
                if upgrade.isPending(playing.videoId) {
                    forget(playing)
                } else {
                    nerdStats.onLosslessRaceEnd(playing.videoId)
                }
            }
        }
        Task { await upgrade.clearCompletedAnswers() }
    }

    // MARK: The second look

    private func start(for song: Song, playing: StreamFormat?, generation: Int, adoptCached: Bool = false, afresh: Bool = false) {
        job?.cancel()
        candidate = nil
        jobVideoId = song.videoId
        let expectedPlaybackGen = player?.playbackGeneration ?? 0
        let bypassCooldown = afresh || singleTrackLosslessOverrideID == song.videoId
        // Show "Switching quality…" immediately only for manual requests; automatic upgrades wait
        // for the 2.5 s continuous-playback cooldown so rapid track skips never flash or burn quota.
        if bypassCooldown {
            status = QualityUpgradeStatus(videoId: song.videoId, phase: .searching)
        }
        // Always run lossless upgrade orchestration at `.userInitiated` priority so iOS never
        // starves source queries behind low-priority background work.
        job = Task(priority: .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.jobVideoId == song.videoId {
                    self.job = nil
                    self.jobVideoId = nil
                }
                self.settle(song)
            }
            if !bypassCooldown {
                // Brief 0.8 s stabilization window on the same playback generation so rapid track
                // skips never burn quota, without stalling lossless upgrades or aborting on brief
                // initial buffering hiccups.
                var elapsedPlayingSeconds: TimeInterval = 0
                let tick: TimeInterval = 0.1
                while elapsedPlayingSeconds < Self.losslessUpgradeCooldown {
                    guard !Task.isCancelled,
                          let player = self.player,
                          player.playbackGeneration == expectedPlaybackGen,
                          player.currentSong?.videoId == song.videoId else {
                        return
                    }
                    if player.playWhenReady && !player.isBuffering {
                        elapsedPlayingSeconds += tick
                    }
                    do {
                        try await Task.sleep(for: .milliseconds(100))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled,
                      let player = self.player,
                      player.playbackGeneration == expectedPlaybackGen,
                      player.currentSong?.videoId == song.videoId,
                      player.playWhenReady else {
                    return
                }
                if !adoptCached {
                    self.status = QualityUpgradeStatus(videoId: song.videoId, phase: .searching)
                }
            }
            // A press asks the sources as they are now (Android `upgradeQualityNow`): an answer
            // cached a minute ago, or a hung zombie socket, is dropped immediately.
            if afresh {
                await self.upgrade.clearCompletedAnswers()
                await self.search?.clearAllAnswers()
            }
            guard !Task.isCancelled,
                  self.player?.playbackGeneration == expectedPlaybackGen,
                  self.player?.currentSong?.videoId == song.videoId else {
                return
            }
            await self.lookForBetterCopy(song, playing: playing, generation: generation, adoptCached: adoptCached, afresh: afresh)
        }
    }

    /// Every way out of a look ends the badge, as Android's `finally` around `swapIn` does:
    /// a path that returned with the status still on searching or proving is closed as
    /// unavailable, and the race the badge reads is ended. A cancelled look's status belongs to
    /// whoever cancelled it: ``setAside(_:)`` and ``forget(_:)`` clear it, and ``start(for:playing:generation:adoptCached:)``
    /// hands it to the look it starts, whose race must not be ended here.
    private func settle(_ song: Song) {
        guard !Task.isCancelled else {
            Self.log("upgrade look for '\(song.title)' stopped: the queue moved on or a new look replaced it", song)
            return
        }
        nerdStats.onLosslessRaceEnd(song.videoId)
        guard status?.videoId == song.videoId, status?.isUpgrading == true else { return }
        if case .upgraded? = status?.phase { return }
        TrackLog.w("PlaybackPolicy", "upgrade look for '\(song.title)' ended without a verdict; unavailable", about: song.videoId)
        finish(song, phase: .unavailable)
    }

    private func lookForBetterCopy(_ song: Song, playing: StreamFormat?, generation: Int, adoptCached: Bool, afresh: Bool = false) async {
        let preservedPhase: QualityUpgradeStatus.Phase? = {
            guard generation > 1, status?.videoId == song.videoId, case .upgraded = status?.phase else { return nil }
            return status?.phase
        }()
        defer {
            if jobVideoId == song.videoId, !Task.isCancelled {
                jobVideoId = nil
                job = nil
                candidate = nil
            }
        }
        guard let player else { return }
        let waited = ContinuousClock.now
        // A cached row is adopted from what the decoder reports, so it waits for it; a resolved row
        // searches after a short grace with the catalogue's length if the start is slow. A
        // row with no catalogue length waits as long as a cached one: with neither length the
        // search refuses to run, and its "nothing better" would stand for the rest of the play.
        let catalogued = QualityUpgrade.Target(song: song).durationSec != nil
        let needsAdoption = adoptCached && !upgrade.isPending(song.videoId)
        let playingSeconds = await playingDuration(
            of: song,
            within: adoptCached || !catalogued ? Self.decoderWait : Self.decoderGrace,
            awaitingMeasurement: needsAdoption
        )
        guard !Task.isCancelled else { return }
        Self.log("second look for '\(song.title)' starts: the decoder's length "
            + (playingSeconds.map { "(\(Int($0.rounded())) s)" } ?? "never came") + " after \(TrackLog.ms(since: waited))ms", song)
        var floor = playing
        // A row nothing resolved has to be adopted now the decoder has reported it (Android
        // `adoptCachedTrack`); one already marked by the resolver is left as it is.
        if adoptCached, !upgrade.isPending(song.videoId) {
            // By now the item has opened, so if the row did resolve after all (a re-minted stream
            // under the same entry), its own verdict stands. Only a row that never resolved is
            // adopted.
            guard player.sources.facts.stream(for: player.sources.engineItemID(for: song)) == nil else { return }
            switch await adoptCachedTrack(song) {
            case .refused:
                if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
                return
            case .awaitingMeasurement:
                guard afresh, upgrade.settledForLess(song.videoId, target: QualityUpgrade.Target(song: song), playing: nil) else {
                    if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
                    return
                }
                floor = nil
                status = QualityUpgradeStatus(videoId: song.videoId, phase: .searching)
            case .adopted(let adoptedFloor):
                floor = adoptedFloor
                status = QualityUpgradeStatus(videoId: song.videoId, phase: .searching)
            }
        }
        // Back on a row that opened its shelved copy whole off the disk (`cachedCopy` picks a whole
        // `#hifi`): it already plays the upgrade, and proving it again would only cross it over to
        // itself. Asked once the item has opened, when the key it opened under is known.
        if let shelved = upgrade.shelved(song.videoId), let slot = player.sources.upgradeSlot(holding: shelved, for: song),
           player.sources.playingFromCache(for: song.videoId), player.sources.playingCacheKey(for: song.videoId) == slot {
            Self.log("second look for '\(song.title)' not needed: it opened its shelved \(shelved.format.summary) off the disk", song)
            upgrade.unshelve(song.videoId)
            finish(song, phase: .upgraded(from: nil, to: shelved.format))
            return
        }
        let searched = ContinuousClock.now
        search?.noteVideoId(song.videoId, title: song.title, artist: song.artist)
        // A copy shelved on an earlier visit is proved again (mostly from disk) instead of searched for.
        var found = upgrade.shelved(song.videoId)
        if found == nil { found = await upgrade.lookAgain(song.videoId, playingDurationSec: playingSeconds.map { Int($0.rounded()) }) }
        guard !Task.isCancelled else { return }
        Self.log("second look for '\(song.title)' answered in \(TrackLog.ms(since: searched))ms: "
            + (found.map { "\($0.format.summary) from \($0.sourceConfigId ?? "\($0.origin)")" } ?? "nothing better"), song)
        guard let found else {
            finishUnavailable(song, restoring: preservedPhase)
            return
        }
        // Found or shelved under a higher ceiling (on Wi-Fi, before the listener left it): asked again
        // here, before it costs data, and again before the cut (Android `swapIn`).
        guard upgrade.permitsForPlayback(found) else {
            Self.log("upgrade dropped: the quality ceiling no longer allows \(found.sourceConfigId ?? found.origin.rawValue)", song)
            finishUnavailable(song, restoring: preservedPhase)
            return
        }
        candidate = found
        // About to cut into the track: its length is the decoder's, waited for now if the search
        // started without it (before the audition opens, so the wait isn't charged to it).
        var decoded = playingSeconds
        if decoded == nil { decoded = await playingDuration(of: song, within: Self.decoderWait) }
        guard !Task.isCancelled else { return }
        // Everything that must still be true before the audio is cut (Android `swapPointFor`).
        guard isStillPlaying(song), !isPinned(song.videoId) else {
            // Proved nothing yet, but the answer is good: kept for a return visit.
            shelve(song, stream: found, fallback: preservedPhase)
            return
        }
        // Too little track left to be worth the fetch, or to swap before a transition: kept for a
        // replay rather than spent on the last seconds (Android `UPGRADE_MIN_REMAINING_MS`).
        guard roomToSwap(length: decoded ?? player.engine.duration) else {
            Self.log("upgrade shelved: too near the end of the track to swap", song)
            shelve(song, stream: found, fallback: preservedPhase)
            return
        }
        let tag = generation <= 1 ? "hifi" : "hifi-\(generation)"
        status = QualityUpgradeStatus(videoId: song.videoId, phase: .proving(found.format))
        upgrade.force(song.videoId, stream: found)
        let reference = decoded ?? (player.engine.duration > 0 ? player.engine.duration : nil)
        let sources = player.sources
        let engine = player.engine
        let warming = ContinuousClock.now

        if found.url.isFileURL {
            // Layer-2 local lossless file: already verified intact on disk — skip network warm & proof.
            await waitOutCrossfade(for: song)
            guard !Task.isCancelled else { return }
        } else {
            upgrade.beginAudition(song.videoId)
            // A clean slot first, as Android's audition does: `hifi` names a slot, and whatever an
            // earlier attempt (or session) left in it belongs to another candidate.
            await player.sources.emptyUpgradeSlot(for: song, stream: found, tag: tag)
            // The copy's header and the bytes at the swap point, ahead of the proof and the swap
            // (Android warms a fixed megabyte from byte zero ahead of `auditionUpgrade`; see
            // `UpgradeWarm`). The copy is read from the playhead onward, so these are the swap's first
            // reads after the cut, and nothing else would fetch them before it. Under the proof's
            // deadline: a server trickling bytes just fast enough to dodge the idle timeout must not
            // hold the upgrade open for good.
            let warmed = await withDeadline(Self.proveTimeout) { @Sendable () async -> WarmedHead? in
                let work = Task.detached(priority: .userInitiated) { () async -> WarmedHead in
                    let layout = await sources.warmUpgradeHead(for: song, stream: found, tag: tag)
                    QualityUpgradeController.log("upgrade warm: header " + (layout.map { "of \($0.headerRange.upperBound) bytes" } ?? "unread (fixed opening)")
                        + " in \(TrackLog.ms(since: warming))ms", song)
                    guard let layout, let reference else { return WarmedHead(layout: nil) }
                    // Where the playhead is once the header is in, not before it: the window has to hold
                    // the swap, and the swap lands wherever the playhead has got to.
                    let position = await engine.position
                    let window = await sources.warmUpgradeSwapPoint(for: song, stream: found, tag: tag, layout: layout, position: position, duration: reference)
                    QualityUpgradeController.log("upgrade warm: swap window " + (window.map { "[\($0.lowerBound), \($0.upperBound))" } ?? "none")
                        + " for \(String(format: "%.1f", position)) s, done at \(TrackLog.ms(since: warming))ms", song)
                    return WarmedHead(layout: layout)
                }
                return await withTaskCancellationHandler {
                    await work.value
                } onCancel: {
                    work.cancel()
                }
            }
            guard !Task.isCancelled else {
                upgrade.endAudition(song.videoId)
                return
            }
            // Not even the header and a few seconds of audio within proveTimeout: a server that slow
            // can't keep the copy playing, so it's dropped now rather than stalling after the cut
            // (Android's audition drops a copy that doesn't buffer in time, for the same reason).
            guard let warmed else {
                upgrade.endAudition(song.videoId)
                TrackLog.w("PlaybackPolicy", "upgrade dropped before it was heard: its opening didn't arrive in \(Self.proveTimeout)", about: song.videoId)
                finishUnavailable(song, restoring: preservedPhase)
                return
            }
            let proving = ContinuousClock.now
            Self.log("upgrade audition: proving \(found.format.summary)", song)
            let proved = await proof(of: song, stream: found, tag: tag, against: reference)
            upgrade.endAudition(song.videoId)
            guard !Task.isCancelled else { return }
            Self.log("upgrade proof: " + (proved.map { "\(String(format: "%.1f", $0)) s long" } ?? "never opened")
                + " against \(reference.map { String(format: "%.1f", $0) } ?? "?") s, in \(TrackLog.ms(since: proving))ms", song)
            guard let proved, lengthsAgree(proved, reference) else {
                TrackLog.w("PlaybackPolicy", "upgrade dropped before it was heard: \(proved.map { "\($0)s against \(reference ?? 0)s" } ?? "it didn't open as promised")",
                           about: song.videoId)
                finishUnavailable(song, restoring: preservedPhase)
                return
            }
            // Never cut into a crossfade (the engine would bail the blend to a cut), nor the instant one
            // ends (Android waits before `swapPointFor`; here it is after the proof, so the proof's own
            // seconds count towards the grace).
            await waitOutCrossfade(for: song)
            guard !Task.isCancelled else { return }
            // The window was twelve seconds past the playhead when it was fetched; a slow fetch, a long
            // proof or a crossfade waited out moves the playhead into it or beyond. Warm again from
            // wherever it is now (bytes already on disk aren't fetched twice), and swap only once all of
            // it is on disk, as Android's audition buffers `UPGRADE_PREBUFFER_MS` past the moving
            // playhead before its verdict. The crossover then reads from disk, and a copy that
            // can't get there in time is let go unheard, not cut over to mid-song and stalled on.
            if let layout = warmed.layout, let reference, isStillPlaying(song) {
                let cache = player.sources.cache
                let key = AudioCacheKey(trackID: song.videoId, rendition: tag)
                let ready = await withDeadline(Self.proveTimeout) { @Sendable () async -> Bool? in
                    let work = Task.detached(priority: .userInitiated) { () async -> Bool in
                        let position = await engine.position
                        guard let window = await sources.warmUpgradeSwapPoint(for: song, stream: found, tag: tag, layout: layout,
                                                                              position: position, duration: reference),
                              let cache else { return true }
                        let ranges = await cache.cachedRanges(of: key)
                        return UpgradeWarm.covers(ranges, window)
                    }
                    return await withTaskCancellationHandler {
                        await work.value
                    } onCancel: {
                        work.cancel()
                    }
                }
                guard !Task.isCancelled else { return }
                guard ready == true else {
                    TrackLog.w("PlaybackPolicy", "upgrade dropped before it was heard: \(Int(UpgradeWarm.windowAfter)) s past the playhead weren't on disk "
                               + (ready == nil ? "within \(Self.proveTimeout)" : "after the warm"), about: song.videoId)
                    finishUnavailable(song, restoring: preservedPhase)
                    return
                }
            }
        }
        guard isStillPlaying(song), !isPinned(song.videoId) else {
            shelve(song, stream: found, fallback: preservedPhase)
            return
        }
        // A blend that began during the hold: the proof is kept for next time rather than thrown away.
        guard !crossfadeReading().isRunning else {
            Self.log("upgrade shelved: a crossfade was still running", song)
            shelve(song, stream: found, fallback: preservedPhase)
            return
        }
        // The proof and the warm take seconds: long enough for the ceiling to drop under them, or the
        // track to near its end (Android asks both again right before `replaceMediaItem`).
        guard upgrade.permitsForPlayback(found) else {
            Self.log("upgrade dropped: the quality ceiling no longer allows \(found.sourceConfigId ?? found.origin.rawValue)", song)
            finishUnavailable(song, restoring: preservedPhase)
            return
        }
        guard roomToSwap(length: reference) else {
            Self.log("upgrade shelved: too near the end of the track to swap", song)
            shelve(song, stream: found, fallback: preservedPhase)
            return
        }

        let previousTag = player.sources.renditionTag(for: song)
        let previousStream = player.sources.forcedStream(for: song)
        let audible = player.currentStream
        let originalID = engine.currentItem?.id
        let preserve = found.format.isLossless == true && !found.format.isDolbyAtmos
            && engine.playWhenReady && originalID != nil && previousTag != tag
        Self.log("upgrade swap at \(String(format: "%.1f", player.engine.position)) s, "
            + "\(TrackLog.ms(since: warming))ms after the warm began", song)
        // Keep "Upgrading quality" active throughout the engine's pre-buffer and crossover so the
        // badge never drops to blank between discovering the URL and audible lossless playback.
        status = QualityUpgradeStatus(videoId: song.videoId, phase: .swapping(found.format))
        if preserve {
            player.beginLosslessHandoff(for: song, tag: tag, stream: found)
        } else {
            player.reopenCurrent(onRendition: tag, stream: found)
        }
        let expectedID = sources.engineItemID(for: song)
        candidate = nil
        upgrade.unshelve(song.videoId)

        let accepted = await watch(song, previousSeconds: reference, expectedItemID: expectedID)
        guard isStillPlaying(song), sources.engineItemID(for: song) == expectedID else { return }
        if preserve, !engine.isSwappingCurrent, engine.currentItem?.id == originalID, originalID != expectedID {
            // Nothing audible changed. Reopening the outgoing stream here would itself cause a gap.
            player.restorePlayingRendition(for: song, tag: previousTag, forced: previousStream, audible: audible)
            guard !Task.isCancelled else { return }
            ManualLosslessMappingStore.shared.clearPending(videoId: song.videoId)
            upgrade.forget(song.videoId)
            shelve(song, stream: found, fallback: preservedPhase)
            return
        }
        guard accepted else {
            guard !Task.isCancelled else { return }
            TrackLog.w("PlaybackPolicy", "upgrade reverted: the replacement failed or disagreed on length", about: song.videoId)
            ManualLosslessMappingStore.shared.clearActive(videoId: song.videoId)
            upgrade.forget(song.videoId)
            upgrade.refuseUpgrades(song.videoId)
            if isStillPlaying(song) { player.reopenCurrent(onRendition: previousTag, stream: previousStream) }
            finishUnavailable(song, restoring: preservedPhase)
            return
        }
        guard !Task.isCancelled, isStillPlaying(song) else { return }
        nerdStats.onLosslessRaceEnd(song.videoId)
        // Promote candidate to active checkmark ONLY now that the audio pipeline is confirmed on it.
        confirmPipelineLosslessActive(for: song, stream: found)
        status = QualityUpgradeStatus(videoId: song.videoId, phase: .upgraded(from: floor, to: found.format))
        TrackLog.d("PlaybackPolicy", "upgraded '\(song.title)' to \(found.format.summary)", about: song.videoId)
        // Wait 2.5 s of stable lossless playback before launching Layer-2 background file download
        // so it never competes with AVPlayer for per-host connections or bandwidth.
        if !found.url.isFileURL, (found.format.isLossless == true || found.format.isDolbyAtmos) {
            scheduleDelayedLosslessFileCache(for: song, stream: found)
        }
        // A lossy win while lossless was asked for: one more look, with this stream as the floor.
        if generation < 2, upgrade.continueAfterLossySwap(song.videoId) {
            await lookForBetterCopy(song, playing: found.format, generation: generation + 1, adoptCached: false)
        } else {
            scheduleNextTrackPreresolve(for: song)
        }
    }

    // MARK: Confirmed pipeline active-state & delayed Layer-2 file cache

    private func confirmPipelineLosslessActive(for song: Song, stream: ResolvedStream) {
        if ManualLosslessMappingStore.shared.confirmCandidateAsActive(videoId: song.videoId) {
            return
        }
        if let pinned = ManualLosslessMappingStore.shared.mapping(for: song.videoId),
           stream.sourceConfigId == nil || stream.sourceConfigId == pinned.sourceConfigId {
            ManualLosslessMappingStore.shared.recordActive(
                videoId: song.videoId,
                sourceConfigId: pinned.sourceConfigId,
                trackId: pinned.trackId
            )
            return
        }
        if let cached = PersistentLosslessMatchStore.shared.match(forVideoId: song.videoId),
           stream.sourceConfigId == nil || stream.sourceConfigId == cached.matchedSourceID {
            ManualLosslessMappingStore.shared.recordActive(
                videoId: song.videoId,
                sourceConfigId: cached.matchedSourceID,
                trackId: cached.externalTrackID
            )
        }
    }

    private func cancelDelayedLosslessFileCache() {
        losslessFileCacheTask?.cancel()
        losslessFileCacheTask = nil
    }

    /// Delays Layer-2 background file download until the audio pipeline has confirmed lossless
    /// playback and played stably without buffering for `losslessFileCacheDelaySeconds` (2.5 s),
    /// preventing bandwidth or per-host connection contention during hot-swap.
    private func scheduleDelayedLosslessFileCache(for song: Song, stream: ResolvedStream, sourceDisplayName: String? = nil) {
        guard !stream.url.isFileURL,
              stream.format.isLossless == true || stream.format.isDolbyAtmos else { return }
        losslessFileCacheTask?.cancel()
        let videoId = song.videoId
        let expectedPlaybackGen = player?.playbackGeneration ?? 0
        losslessFileCacheTask = Task(priority: .utility) { @MainActor [weak self] in
            var stableSeconds: TimeInterval = 0
            while stableSeconds < Self.losslessFileCacheDelaySeconds {
                guard !Task.isCancelled,
                      let self,
                      let player = self.player,
                      player.playbackGeneration == expectedPlaybackGen,
                      player.currentSong?.videoId == videoId else { return }
                if player.isPlaying,
                   !player.engine.isSwappingCurrent,
                   !player.engine.isBuffering,
                   PlayerQuality.isCurrentlyLossless(player: player) {
                    stableSeconds += 0.25
                } else {
                    stableSeconds = 0
                }
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled,
                  let self,
                  let player = self.player,
                  player.playbackGeneration == expectedPlaybackGen,
                  player.currentSong?.videoId == videoId,
                  !player.engine.isSwappingCurrent,
                  PlayerQuality.isCurrentlyLossless(player: player) else { return }
            // The optional whole-file cache must not keep downloading the previous track while
            // the next one is opening/upgrading. Hold the task through its lifetime, not just
            // until it is scheduled; cancellation leaves completed cache entries intact.
            if let download = LosslessAudioFileCache.shared.cacheInBackgroundIfEligible(
                videoId: videoId,
                stream: stream,
                sourceDisplayName: sourceDisplayName
            ) {
                await withTaskCancellationHandler {
                    await download.value
                } onCancel: {
                    download.cancel()
                }
            }
        }
    }

    // MARK: Next-track lightweight Layer-1 pre-resolve

    private func cancelNextTrackPreresolve() {
        nextTrackPreresolveTask?.cancel()
        nextTrackPreresolveTask = nil
        nextTrackPreresolvedForVideoId = nil
    }

    /// Once the current track has played stably for ≥ 4 s and its own lossless upgrade is complete
    /// (or already local/cached), quietly pre-resolves ONLY the next upcoming track in queue into
    /// Layer-1 (`PersistentLosslessMatchStore`) + session URL cache at `.utility` priority with
    /// zero audio-byte contention.
    private func scheduleNextTrackPreresolve(for currentSong: Song) {
        guard AudioRouteLosslessGate.allowsLosslessForCurrentRoute,
              ceiling?.effectiveQuality == .lossless,
              let search else { return }
        guard nextTrackPreresolvedForVideoId != currentSong.videoId else { return }
        nextTrackPreresolveTask?.cancel()
        nextTrackPreresolvedForVideoId = currentSong.videoId
        let currentVideoId = currentSong.videoId
        let expectedPlaybackGen = player?.playbackGeneration ?? 0

        nextTrackPreresolveTask = Task(priority: .utility) { @MainActor [weak self] in
            var stableSeconds: TimeInterval = 0
            while stableSeconds < Self.nextTrackPreresolveDelaySeconds {
                guard !Task.isCancelled,
                      let self,
                      let player = self.player,
                      player.playbackGeneration == expectedPlaybackGen,
                      player.currentSong?.videoId == currentVideoId else { return }
                if player.playWhenReady && !player.isBuffering {
                    if player.position >= Self.nextTrackPreresolveDelaySeconds {
                        break
                    }
                    stableSeconds += 0.5
                }
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled,
                  let self,
                  let player = self.player,
                  player.playbackGeneration == expectedPlaybackGen,
                  player.currentSong?.videoId == currentVideoId,
                  player.playWhenReady,
                  self.ceiling?.effectiveQuality == .lossless,
                  AudioRouteLosslessGate.allowsLosslessForCurrentRoute else { return }

            guard let nextIdx = player.queueState.nextIndex,
                  player.queueState.songs.indices.contains(nextIdx) else { return }
            let nextSong = player.queueState.songs[nextIdx]
            guard nextSong.videoId != currentVideoId,
                  !nextSong.isVideo,
                  nextSong.localUri == nil,
                  PlaybackSourceFactory.localFileURL(of: nextSong) == nil,
                  player.sources.savedFile(nextSong) == nil,
                  player.sources.networkSource(nextSong) == nil,
                  SourceRegistry.parseTrackKey(nextSong.videoId) == nil,
                  !self.isPinned(nextSong.videoId) else { return }

            let preResolve = Task.detached(priority: .utility) {
                await search.preResolveNextTrack(nextSong)
            }
            await withTaskCancellationHandler {
                await preResolve.value
            } onCancel: {
                preResolve.cancel()
            }
        }
    }

    nonisolated private static func log(_ message: String, _ song: Song) {
        TrackLog.d("PlaybackPolicy", message, about: song.videoId)
    }

    /// The queue moved off the track (or it was pinned) with a good answer in hand: the answer is
    /// kept for a return visit and the badge goes out, rather than reading "Upgrading quality"
    /// the next time this track plays.
    private func shelve(_ song: Song, stream: ResolvedStream, fallback: QualityUpgradeStatus.Phase? = nil) {
        upgrade.shelve(song.videoId, stream: stream)
        nerdStats.onLosslessRaceEnd(song.videoId)
        if status?.videoId == song.videoId, status?.isUpgrading == true {
            status = fallback.map { QualityUpgradeStatus(videoId: song.videoId, phase: $0) }
        }
    }

    private func finishUnavailable(_ song: Song, restoring fallback: QualityUpgradeStatus.Phase?) {
        upgrade.unshelve(song.videoId)
        if fallback == nil {
            ManualLosslessMappingStore.shared.clearActive(videoId: song.videoId)
        } else {
            ManualLosslessMappingStore.shared.clearPending(videoId: song.videoId)
        }
        finish(song, phase: fallback ?? .unavailable)
    }

    private func finish(_ song: Song, phase: QualityUpgradeStatus.Phase) {
        nerdStats.onLosslessRaceEnd(song.videoId)
        // Nothing found, or a copy that didn't hold up: nothing to come back for.
        if phase == .unavailable { upgrade.unshelve(song.videoId) }
        if status?.videoId == song.videoId { status = QualityUpgradeStatus(videoId: song.videoId, phase: phase) }
    }

    /// Whether enough of a track `length` seconds long is left to swap in: ``minRemaining``, and with a
    /// crossfade or Automix on, enough for the swap to be done before the transition starts. The
    /// engine holds transitions while its crossover has the standby deck (up to ``swapHold``), and
    /// one due meanwhile came late or as a hard cut. Unknown length is a yes.
    private func roomToSwap(length: TimeInterval?) -> Bool {
        guard let player, let length, length > 0 else { return true }
        let transition = settings.smartFadeEnabled ? TimeInterval(AppSettings.crossfadeRange.upperBound) : TimeInterval(settings.crossfadeSeconds)
        let room = max(minRemaining, transition > 0 ? transition + Self.swapHold : 0)
        return length - player.engine.position >= room
    }

    private func crossfadeReading() -> CrossfadeReading {
        if let crossfadeOverride { return crossfadeOverride() }
        guard let engine = player?.engine else { return CrossfadeReading(isRunning: false, sinceEnded: nil) }
        return CrossfadeReading(isRunning: engine.isTransitioning, sinceEnded: engine.timeSinceLastTransition)
    }

    /// Holds while a crossfade is in flight (bounded by ``crossfadeWait``), then until one that has
    /// just ended is ``afterCrossfade`` behind (Android's two waits before the swap). Returns early
    /// if the job is cancelled.
    private func waitOutCrossfade(for song: Song) async {
        let deadline = ContinuousClock.now + Self.crossfadeWait
        while crossfadeReading().isRunning, ContinuousClock.now < deadline {
            guard (try? await Task.sleep(for: Self.crossfadePoll)) != nil else { return }
        }
        // Read again after each hold: a blend that began and ended during it starts the grace over.
        while let since = crossfadeReading().sinceEnded, since < Self.afterCrossfade {
            let hold = Self.afterCrossfade - since
            Self.log("upgrade holding \(Int(hold * 1_000))ms: a transition just ended", song)
            guard (try? await Task.sleep(for: .seconds(hold))) != nil else { return }
        }
    }

    /// The decoder's length for the playing row, once it has one (a few seconds at most).
    ///
    /// The stream resolves while the engine is still opening the item, when `engine.duration` is
    /// only the catalogue's figure (PlayableItem's placeholder); the decoder's own length lands when
    /// the item has opened, so the wait is for that (Android read `player.duration`).
    private func playingDuration(of song: Song, within wait: Duration, awaitingMeasurement: Bool = false) async -> TimeInterval? {
        let deadline = ContinuousClock.now + wait
        var knownDuration: TimeInterval?
        while ContinuousClock.now < deadline, !Task.isCancelled, isStillPlaying(song) {
            if let player,
               let itemID = Optional(player.sources.engineItemID(for: song)),
               player.engine.currentItem?.id == itemID,
               !player.engine.isBuffering,
               let decoded = player.engine.decodedDuration, decoded > 0 {
                knownDuration = decoded
                let measurementReady = !awaitingMeasurement
                    || player.sources.facts.stream(for: itemID) != nil
                    || (player.engine.stats?.itemID == itemID
                        && player.engine.stats.flatMap({ PlayerNerdStatsText.mimeType(forCodec: $0.codec) }) != nil)
                if measurementReady { return decoded }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return knownDuration
    }

    private func isStillPlaying(_ song: Song) -> Bool {
        guard let current = player?.currentSong else { return false }
        return current.queueEntryId == song.queueEntryId && current.videoId == song.videoId
    }

    /// What the copy's warm-up left to go on: the layout of its file, when its container could be read.
    private struct WarmedHead: Sendable {
        var layout: UpgradeWarm.Layout?
    }

    // MARK: The cached-track half (Android `adoptCachedTrack`)

    private enum CachedAdoption {
        /// Not a candidate (already lossless/Atmos, saved download, or blank target).
        case refused
        /// Playing from cache without decoder format measurement yet.
        case awaitingMeasurement
        /// Now pending. The floor is how good the bytes already on disk measured — nil when
        /// nothing could say.
        case adopted(StreamFormat?)
    }

    /// Decides whether a track nothing resolved is worth a second look, now that the decoder has
    /// settled enough to say what it is playing (Android `adoptCachedTrack`).
    ///
    /// Two questions need the player rather than the queue entry. **What codec is actually coming
    /// out**: a cache entry can already hold the FLAC a previous session upgraded to, and hunting a
    /// lossless copy of a lossless track buys a break in the audio for nothing — and a codec the
    /// renderer is reporting for some *other* track has to be treated the same as no answer at all,
    /// because the two are indistinguishable (Android's `audioFormatFor`). **Whether the listener
    /// owns the file**: a download plays from its own copy on disk, and the second look would spend
    /// data replacing a file the user deliberately saved.
    private func adoptCachedTrack(_ song: Song) async -> CachedAdoption {
        guard let player else { return .refused }
        guard player.sources.savedFile(song) == nil else { return .refused }
        let itemID = player.sources.engineItemID(for: song)
        // The decoder must be reporting THIS item: after a queue advance the renderer still names
        // the outgoing track's codec for a moment, and reading it here cost Android a track its
        // upgrade for the rest of the session.
        guard player.engine.currentItem?.id == itemID,
              let stats = player.engine.stats, stats.itemID == itemID,
              let mime = PlayerNerdStatsText.mimeType(forCodec: stats.codec) else { return .awaitingMeasurement }
        // Dolby Atmos is final: a kept Atmos copy playing from disk is not "less than lossless" to
        // be searched past and swapped for the same mix as a stream.
        guard !mime.contains("eac3") else { return .refused }
        let target = QualityUpgrade.Target(song: song)
        let durationSec = player.engine.duration > 0 ? Int(player.engine.duration.rounded()) : nil
        if QualityUpgrade.isSevereMismatch(expectedSec: target.durationSec, actualSec: durationSec) {
            TrackLog.w(
                "PlaybackPolicy",
                "cached rendition duration mismatch: playing \(durationSec ?? 0)s vs catalogue \(target.durationSec ?? 0)s "
                    + "for \(song.videoId); discarding cache rendition",
                about: song.videoId
            )
            if let cache = player.sources.cache, let key = player.sources.playingCacheKey(for: song.videoId) {
                await cache.discardRendition(key)
            }
        }
        let floor = await cachedFloor(for: song, stats: stats, durationSec: durationSec)
        guard upgrade.adoptUnresolved(song.videoId, uri: playbackURI(for: song), target: target,
                                      playingMime: mime, playing: floor) else { return .refused }
        return .adopted(floor)
    }

    /// How good the bytes already on disk are (Android `cachedFloor`), in the only terms a track
    /// nothing resolved can be measured in: the decoder's bitrate where it states one (MP4/AAC
    /// usually does), otherwise the cache entry's full size over the decoder's runtime — which is
    /// what a YouTube entry needs, since WebM/Opus states no bitrate at all.
    ///
    /// The codec is deliberately not filled in: ``StreamFormat/isLossless`` reads it, and a name
    /// carried over from the decoder's MIME type would have to be translated to be recognised —
    /// where being wrong means claiming a cached stream is already lossless. Only the bitrate is
    /// wanted; ``QualityUpgrade/adoptUnresolved(_:uri:target:playingMime:playing:)`` settles the
    /// lossless question separately, from the MIME type itself.
    private func cachedFloor(for song: Song, stats: PlaybackStats, durationSec: Int?) async -> StreamFormat? {
        if let kbps = stats.bitrateKbps, kbps > 0 { return StreamFormat(kbps: kbps) }
        guard let durationSec, durationSec > 0, let player else { return nil }
        let bytes = await player.sources.playingContentLength(for: song.videoId)
        guard bytes > 0 else { return nil }
        return StreamFormat(kbps: Int(bytes * 8 / Int64(durationSec) / 1_000))
    }

    /// Whether the replacement's length is within the listener's slack of the one playing.
    /// Unknown on the playing side is a yes: there is nothing to disagree with.
    func lengthsAgree(_ candidate: TimeInterval, _ playing: TimeInterval?) -> Bool {
        guard let playing, playing > 0 else { return true }
        return abs(candidate - playing) <= TimeInterval(settings.upgradeLengthSlackSeconds) + 0.5
    }

    /// Opens the found copy without playing it and reads its length: a dead URL, a refused
    /// range or a container that won't parse is found out here rather than in the listener's ears.
    ///
    /// An add-on's segmented copy (a fragmented MP4 through the cache) answers only once all of it
    /// has arrived: AVFoundation reads every fragment before it reports the file's length, tracks
    /// or readiness, and the swap waits on the same read, so the proof can't skip it. How
    /// long that takes grows with the copy, so past ``proveTimeout`` the proof goes on while the
    /// copy arrives faster than it plays, which is what Android's audition asks of a copy too.
    ///
    /// Bounded however the copy behaves: only bytes that arrive during the proof count, it
    /// ends once nothing has arrived for ``proveStall`` and at ``proveCeiling`` regardless, and each
    /// look at the cache is under the check's own deadline.
    private func proof(of song: Song, stream: ResolvedStream, tag: String, against reference: TimeInterval?) async -> TimeInterval? {
        if !usesDefaultProof { return await prove(song, stream, tag) }
        let clock = proofClock
        guard let player else { return nil }
        let cache = player.sources.cache
        let key = AudioCacheKey(trackID: song.videoId, rendition: tag)
        let look = { @Sendable () async -> Arrival? in await QualityUpgradeController.arrival(of: key, in: cache) }
        // Only what arrives from here on counts. The slot can already hold most of the copy (a press
        // after an attempt at the same URL keeps its bytes), and counted, that head start passed a
        // copy nothing more was arriving for as one arriving faster than it plays.
        var arrived = await withDeadline(clock.check, look)
        // A start read that didn't answer in time is taken from the first one that does, not as an
        // empty slot: a head start counted from zero is the very thing being ruled out.
        var before = arrived?.bytes
        // Silent: the row still plays its old copy, and this one may yet be refused.
        let factory = player.sources.forcedAssetFactory(for: song, stream: stream, tag: tag, silent: true)
        let promised = stream.format
        let videoId = song.videoId
        let opening = Task.detached(priority: .userInitiated) { () -> TimeInterval? in
            guard let asset = try? await factory() else { return nil }
            guard let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
            // What the decoder is handed, against what the source promised (Android's audition
            // verdict): a copy that promised lossless and decodes lossy buys a break in the
            // audio for nothing, under a "Lossless" badge. A codec nothing states is let through, as
            // on Android: only a stated one can contradict the promise.
            if promised.isLossless == true, let mime = try? await AudioFormatMeasurement.measure(asset: asset)?.mimeType,
               !NerdStats.isLosslessMime(mime) {
                TrackLog.w("PlaybackPolicy", "upgrade refused: it promised \(promised.summary), the decoder was handed \(mime)", about: videoId)
                return nil
            }
            return duration.seconds
        }
        defer { opening.cancel() }
        let started = ContinuousClock.now
        var lastArrival = started
        while true {
            if let answer = await withDeadline(clock.check, { () async -> TimeInterval?? in .some(await opening.value) }) {
                return answer
            }
            guard !Task.isCancelled else { return nil }
            // A look that doesn't answer in time (the entry held by a fetch that never ends) is
            // nothing new arriving.
            if let now = await withDeadline(clock.check, look) {
                // The stall clock starts when the slot could first be read, not before it.
                if before == nil { before = now.bytes; lastArrival = .now }
                if now.bytes > (arrived?.bytes ?? now.bytes) { lastArrival = .now }
                arrived = now
            }
            let elapsed = ContinuousClock.now - started
            guard elapsed >= clock.timeout else { continue }
            guard let progress = arrived, let baseline = before, progress.length > 0, let reference else { return nil }
            let arrivedSeconds = Double(progress.bytes - baseline) / Double(progress.length) * reference
            let summary = "\(String(format: "%.1f", arrivedSeconds)) s of audio arrived in \(TrackLog.ms(since: started))ms"
            // A copy already whole on disk (a shelved one proved again) has nothing left to arrive:
            // only the decoder's report is outstanding, and only the ceiling bounds that.
            let complete = progress.bytes >= progress.length
            if elapsed >= clock.ceiling {
                TrackLog.w("PlaybackPolicy", "upgrade proof given up at its \(clock.ceiling) ceiling: \(summary)", about: song.videoId)
                return nil
            }
            if !complete, ContinuousClock.now - lastArrival >= clock.stall {
                TrackLog.w("PlaybackPolicy", "upgrade proof given up: nothing arrived for \(TrackLog.ms(since: lastArrival))ms, "
                           + "\(progress.bytes) of \(progress.length) bytes in (\(summary))", about: song.videoId)
                return nil
            }
            guard complete || arrivedSeconds > elapsed / .seconds(1) else {
                TrackLog.w("PlaybackPolicy", "upgrade proof given up: the copy arrives slower than it plays (\(summary))", about: song.videoId)
                return nil
            }
        }
    }

    /// How much of an upgrade slot's copy is on disk, against its whole length.
    private struct Arrival: Sendable {
        var length: Int64
        var bytes: Int64
    }

    nonisolated private static func arrival(of key: AudioCacheKey, in cache: AudioStreamCache?) async -> Arrival? {
        guard let cache else { return nil }
        let length = await cache.contentLength(of: key)
        let bytes = await cache.cachedRanges(of: key).reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
        return Arrival(length: length, bytes: bytes)
    }

    /// After the swap: waits until the replacement rendition has actually become current on the
    /// engine, finished buffering, started sounding (when playing), reports a matching length, and
    /// has published decoder stats so the quality badge transitions directly from "Upgrading quality"
    /// to "Lossless" / "Hi-Res Lossless" without a blank gap. False if it disagrees, fails, or times out.
    private func watch(_ song: Song, previousSeconds: TimeInterval?, expectedItemID: String) async -> Bool {
        // The copy becomes current when the engine's crossover (or fallback cut-over) lands
        // (``AudioPlayerEngine/replaceCurrent(with:)``): its ``watchTimeout`` starts then.
        var deadline = ContinuousClock.now + Self.swapTimeout + Self.watchTimeout
        var landed = false
        var statsGraceDeadline: ContinuousClock.Instant?
        var abandonedGraceDeadline: ContinuousClock.Instant?
        let hasReference = (previousSeconds ?? 0) > 0
        while ContinuousClock.now < deadline {
            guard let player, isStillPlaying(song) else { return true }
            guard player.sources.engineItemID(for: song) == expectedItemID else { return false }
            if let error = player.engine.lastError,
               error.itemID == player.engine.currentItem?.id || error.itemID == expectedItemID,
               error.isPermanent || !error.willRetry || (!player.engine.isLoadingItem && !player.engine.playWhenReady) {
                return false
            }
            let current = player.engine.currentItem?.id == expectedItemID && !player.engine.isSwappingCurrent
            if current {
                abandonedGraceDeadline = nil
                if !landed {
                    landed = true
                    deadline = ContinuousClock.now + Self.watchTimeout
                }
            } else if !landed && !player.engine.isSwappingCurrent && !player.engine.isLoadingItem {
                // Swap finished/aborted without loading `expectedItemID`: fail fast (1.5 s grace)
                // instead of spinning blindly until the full swapTimeout + watchTimeout expires.
                if abandonedGraceDeadline == nil {
                    abandonedGraceDeadline = ContinuousClock.now + .milliseconds(1_500)
                } else if let grace = abandonedGraceDeadline, ContinuousClock.now >= grace {
                    return false
                }
            } else {
                abandonedGraceDeadline = nil
            }
            if current, !player.engine.isBuffering, (player.engine.isPlaying || !player.engine.playWhenReady) {
                let decoded = player.engine.decodedDuration
                if !hasReference || (decoded ?? 0) > 0 {
                    if hasReference, let decoded, !lengthsAgree(decoded, previousSeconds) {
                        return false
                    }
                    // Wait briefly (up to 1.5 s) for decoder stats on the new item so the UI badge
                    // switches directly from "Upgrading quality" to "Lossless" / "Hi-Res Lossless"
                    // with zero blank gap in between.
                    if player.engine.stats?.itemID == expectedItemID {
                        return true
                    }
                    if statsGraceDeadline == nil {
                        statsGraceDeadline = ContinuousClock.now + .milliseconds(1_500)
                    } else if let grace = statsGraceDeadline, ContinuousClock.now >= grace {
                        return true
                    }
                }
            }
            guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return true }
        }
        return false
    }
}
