import BitChordCore
import Foundation
import Lyrics
import Observation

/// The lyrics for whatever is playing, owned by the app rather than by the player screen
/// (Android: the lyrics state in `MainViewModel`, fed by the `LaunchedEffect` in MainActivity's
/// app composable).
///
/// The lookup starts when the *track* changes, not when the player opens: by the time the
/// listener opens Now Playing the lines are usually there already, and closing and reopening the
/// player finds the same session with the same lines, instead of a new one showing the loading
/// placeholder again. One session per track: it is replaced when the track changes (so nothing of
/// the last track's lookup, provider choice or manual fetches can reach the new one) and kept for
/// as long as the track is current. The Now Playing strip, the lyrics panel and the provider sheet
/// all read ``session``.
@MainActor
@Observable
final class CurrentTrackLyrics {
    /// The current track's lyrics.
    private(set) var session: LyricsSession
    /// Persistent translation controller owned by the app so switching Cover ↔ Lyrics, opening
    /// Queue, rotating, closing Now Playing, or locking the screen never destroys translated lines
    /// or resets the user's translation toggle.
    let translation = LyricsTranslationController()
    /// Which track ``session`` belongs to.
    @ObservationIgnored private(set) var trackId: String?

    @ObservationIgnored private let makeSession: @MainActor () -> LyricsSession
    @ObservationIgnored private var tracker: ChangeTracker?
    @ObservationIgnored private var pretranslateTracker: ChangeTracker?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var pretranslateTask: Task<Void, Never>?
    @ObservationIgnored private var lastTrackChangeAt: ContinuousClock.Instant?
    private static let rapidSkipWindow: Duration = .milliseconds(350)
    private static let rapidSkipDebounce: Duration = .milliseconds(180)
    /// Debounce before silently pre-translating foreign lyrics so rapid track skips never waste API quota.
    private static let pretranslateDebounce: Duration = .milliseconds(1_200)

    /// What re-runs the lookup, as in Android's `LaunchedEffect(song.videoId, player.durationMs,
    /// syncedLyrics, lyricsSources)`: the track, the player's own length (it lands a beat after
    /// the track), and the two lyric settings — so turning a source on or off applies to the
    /// track already playing, not only the next one.
    struct Key: Equatable {
        var videoId: String?
        var playerDurationMs: Int
        var syncedLyrics: Bool
        var lyricsSources: [String]
    }

    init(makeSession: @escaping @MainActor () -> LyricsSession) {
        self.makeSession = makeSession
        session = makeSession()
    }

    convenience init(repository: LyricsRepository) {
        self.init { LyricsSession(repository: repository) }
    }

    /// Follows `player` and `settings` from now on, loading as the key changes (and once now).
    func follow(player: PlayerController, settings: AppSettings) {
        tracker?.cancel()
        tracker = ChangeTracker.track({ [weak player] in
            Self.key(song: player?.currentSong, playerDuration: player?.duration ?? 0, settings: settings)
        }) { [weak self, weak player] _ in
            guard let self, let player else { return }
            self.update(song: player.currentSong, playerDuration: player.duration, settings: settings)
        }
        pretranslateTracker?.cancel()
        pretranslateTracker = ChangeTracker.track({ [weak self, weak player] in
            PretranslateKey(
                videoId: self?.trackId,
                lineCount: self?.session.lines?.count ?? 0,
                firstLine: self?.session.lines?.first?.text ?? "",
                preferredLanguage: settings.translationLanguage,
                title: player?.currentSong?.title ?? "",
                artist: player?.currentSong?.artist ?? ""
            )
        }) { [weak self, weak player] _ in
            guard let self, let player else { return }
            self.schedulePretranslationIfNeeded(song: player.currentSong, settings: settings)
        }
    }

    func stopFollowing() {
        debounceTask?.cancel()
        debounceTask = nil
        pretranslateTask?.cancel()
        pretranslateTask = nil
        session.reset()
        tracker?.cancel()
        tracker = nil
        pretranslateTracker?.cancel()
        pretranslateTracker = nil
    }

    private struct PretranslateKey: Equatable {
        var videoId: String?
        var lineCount: Int
        var firstLine: String
        var preferredLanguage: String
        var title: String
        var artist: String
    }

    private func schedulePretranslationIfNeeded(song: Song?, settings: AppSettings) {
        pretranslateTask?.cancel()
        pretranslateTask = nil
        guard let song,
              song.videoId == trackId,
              let loadedLines = session.lines,
              !loadedLines.isEmpty else { return }

        // Skip embedded bilingual sheets — they already carry translations with zero API cost.
        let expectedVideoId = song.videoId
        // Match LyricsPanel's Traditional Chinese target (`zh-TW`) so pre-translation populates
        // the exact same cache key & single-flight slot that the translate button awaits.
        let targetLang = LyricsTranslationTarget.resolve(preferred: "zh-TW", appLanguageTag: "zh-TW")
        let metadata = LyricsTranslationTrackMetadata(
            title: song.title,
            artist: song.artist,
            durationMs: song.durationMillis
        )
        let linesSnapshot = loadedLines

        pretranslateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.pretranslateDebounce)
            guard !Task.isCancelled, let self, self.trackId == expectedVideoId else { return }
            let worker = Task.detached(priority: .utility) {
                await LyricsTranslator.shared.preTranslateIfEligible(
                    trackId: expectedVideoId,
                    lines: linesSnapshot,
                    targetLanguage: targetLang,
                    metadata: metadata
                )
            }
            await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
    }

    static func key(song: Song?, playerDuration: TimeInterval, settings: AppSettings) -> Key {
        Key(
            videoId: song?.videoId,
            playerDurationMs: playerDuration > 0 ? Int(playerDuration * 1_000) : 0,
            syncedLyrics: settings.syncedLyrics,
            lyricsSources: settings.lyricsSources.map(\.rawValue).sorted()
        )
    }

    /// Android's `MainViewModel.loadLyrics` call site: the player's length, and the catalogue's
    /// where it has none yet (a paused track the engine never finished preparing reports no
    /// duration at all, and a lookup that waited for one would wait for ever); a downloaded or
    /// imported file is read for its own lyrics first. Loading what is already loaded is a
    /// cheap no-op inside the session.
    func update(song: Song?, playerDuration: TimeInterval, settings: AppSettings) {
        debounceTask?.cancel()
        debounceTask = nil
        guard let song else {
            if trackId != nil {
                pretranslateTask?.cancel()
                pretranslateTask = nil
                trackId = nil
                session.reset()
                session = makeSession()
                translation.configure(trackId: "", lines: nil, preferredLanguage: "zh-TW", appLanguageTag: "zh-TW")
            }
            return
        }
        let trackChanged = song.videoId != trackId
        var isRapidSkip = false
        if trackChanged {
            pretranslateTask?.cancel()
            pretranslateTask = nil
            let now = ContinuousClock.now
            isRapidSkip = lastTrackChangeAt.map { now - $0 < Self.rapidSkipWindow } ?? false
            lastTrackChangeAt = now
            trackId = song.videoId
            // Cancel the previous session's in-flight HTTP lookups immediately before replacing it.
            session.reset()
            session = makeSession()
        }
        let durationMs = playerDuration > 0 ? Int(playerDuration * 1_000) : song.durationMillis
        let track = LyricsTrack(
            videoId: song.videoId,
            title: song.title,
            artist: song.artist,
            album: song.albumName,
            durationMs: durationMs,
            localFileURL: PlaybackSourceFactory.localFileURL(of: song)
        )
        let preferences = LyricsPreferences(settings: settings)
        if isRapidSkip {
            let targetVideoId = song.videoId
            let targetSession = session
            debounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.rapidSkipDebounce)
                guard !Task.isCancelled, let self, self.trackId == targetVideoId, self.session === targetSession else { return }
                self.debounceTask = nil
                targetSession.load(track, preferences: preferences)
            }
            return
        }
        session.load(track, preferences: preferences)
    }
}
