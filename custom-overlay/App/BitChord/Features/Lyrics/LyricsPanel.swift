import BitChordCore
import Lyrics
import SwiftUI

/// The full lyrics, inside Now Playing (ports `LyricsPanel` and its translate / romanize discs
/// from ui/player/PlayerLyrics.kt and NowPlayingScreen.kt).
///
/// Apple Music's lyrics view: big tight type, the line being sung lit word by word, everything
/// else falling out of focus the further it is from it. Scrolling by hand clears the blur and
/// suspends the auto-follow so you can read ahead; a moment after you stop it goes back to the
/// song. Tapping a line seeks to it.
///
/// The lyrics come from the player's ``LyricsSession`` in the environment (one lookup shared with
/// the strip over the scrubber and the provider sheet); without one — the panel shown on its own —
/// it looks the playing track up itself. Translation state likewise comes from an injected
/// ``LyricsTranslationController`` when the player provides one, so the status line and the strip
/// agree with the panel; otherwise the panel keeps its own.
struct LyricsPanel: View {
    /// When true (tapped from the single-line lyric preview strip above the scrubber), immediately
    /// centers the currently sung line on first layout without flashing or scrolling from line 1.
    var centerOnInitialOpen: Bool = false

    @Environment(AppModel.self) private var app: AppModel?
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var injectedSession: LyricsSession?
    @Environment(LyricsTranslationController.self) private var injectedTranslation: LyricsTranslationController?
    @Environment(LyricsShareController.self) private var share: LyricsShareController?
    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(\.scenePhase) private var scenePhase

    @State private var ownSession: LyricsSession?
    @State private var ownTranslation = LyricsTranslationController()
    @State private var clock = LyricFrameClock()
    @State private var showingLyricsTools = false

    private var session: LyricsSession? { injectedSession ?? ownSession }
    private var translation: LyricsTranslationController { injectedTranslation ?? ownTranslation }
    private var trackKey: String { player?.currentSong?.videoId ?? "" }
    private var displayedSourceLines: [LyricLine] { translation.primaryLines ?? (session?.lines ?? []) }
    private var livePositionMs: Int {
        guard let player else { return 0 }
        let live = player.engine.livePosition
        let seconds = live > 0 ? live : player.position
        return LyricsOffset.adjustedPosition(positionMs: Int(seconds * 1_000), offsetMs: settings.lyricsOffsetMs)
    }

    var body: some View {
        LyricsPanelContent(
            lines: displayedSourceLines,
            subLines: translation.subLines,
            looking: !(session?.isChecked ?? false),
            trackKey: trackKey,
            clock: clock,
            initialPositionMs: livePositionMs,
            centerOnInitialOpen: centerOnInitialOpen,
            isPlaying: player?.isPlaying ?? false,
            translation: translation,
            onSeek: seek,
            onOpenSourceMenu: { showingLyricsTools = true }
        )
        .sheet(isPresented: $showingLyricsTools) {
            if let activeSession = session {
                LyricsProviderSheet()
                    .environment(activeSession)
                    .presentationDetents([.medium, .large])
            } else {
                LyricsProviderSheet()
                    .presentationDetents([.medium, .large])
            }
        }
        .background {
            if let player {
                LyricClockFeed(player: player, clock: clock, offsetMs: settings.lyricsOffsetMs, trackKey: trackKey)
            }
        }
        .onAppear {
            if injectedSession == nil, ownSession == nil {
                ownSession = LyricsSession(repository: app?.lyrics ?? .shared)
            }
        }
        .task(id: ownLookupKey) { loadOwnLookup() }
        .onChange(of: translationKey, initial: true) {
            let metadata = player?.currentSong.map { song in
                let durationMs = (player?.duration ?? 0) > 0 ? Int((player?.duration ?? 0) * 1_000) : song.durationMillis
                return LyricsTranslationTrackMetadata(title: song.title, artist: song.artist, durationMs: durationMs)
            }
            translation.configure(
                trackId: trackKey,
                lines: session?.lines,
                preferredLanguage: "zh-TW",
                appLanguageTag: "zh-TW",
                trackMetadata: metadata
            )
        }
        .onChange(of: runnable, initial: true) { clock.isRunnable = runnable }
        // The panel's own lines, and the player's sleeve, for the card: the pick indexes into these
        // and the sheet draws them, so a new track or a re-fetched verse starts the pick over rather
        // than leaving stale indices behind.
        .onChange(of: shareKey, initial: true) {
            share?.configure(song: player?.currentSong, trackKey: trackKey, lines: displayedSourceLines,
                             subLines: translation.subLines,
                             artworkUrl: player?.currentSong?.thumbnailUrl)
        }
        // `onDisappear` stops the display link; coming back with nothing else changed (a cover
        // dismissed over the player) has to start it again rather than wait for the next report,
        // and catch up with the engine first.
        .onAppear {
            clock.isRunnable = runnable
            clock.resume()
            translation.ensureConsistencyIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                translation.ensureConsistencyIfNeeded()
            }
        }
        .onChange(of: translation.notice) { _, notice in
            guard let notice else { return }
            player?.notice = QueueNotice(message: LyricsStatus.message(for: notice.kind), symbol: nil)
        }
        .onDisappear { clock.stop() }
    }

    private var runnable: Bool {
        chrome.active && scenePhase == .active && (app?.isInForeground ?? true)
    }

    /// Everything the translation is keyed on (Android: `remember(trackId, translationLanguage,
    /// lyrics)`). The whole line list, not a summary of it: another provider's answer for the same
    /// song usually has the same line count and first line but different timings, and the
    /// translation and the strip must follow it.
    private var translationKey: TranslationKey {
        TranslationKey(track: trackKey, title: player?.currentSong?.title ?? "", artist: player?.currentSong?.artist ?? "",
                       language: settings.translationLanguage, lines: session?.lines,
                       session: session.map(ObjectIdentifier.init))
    }

    private struct TranslationKey: Equatable {
        var track: String
        var title: String
        var artist: String
        var language: String
        var lines: [LyricLine]?
        var session: ObjectIdentifier?
    }

    /// Everything the pick mode's lines and card are keyed on (Android's
    /// `LaunchedEffect(song.videoId, lines)` and the artwork the card carries).
    private struct ShareKey: Equatable {
        var song: Song?
        var lines: [LyricLine]
        var subLines: [LyricLine]?
        var artworkUrl: String?
    }

    private var shareKey: ShareKey {
        ShareKey(song: player?.currentSong, lines: displayedSourceLines, subLines: translation.subLines,
                 artworkUrl: player?.currentSong?.thumbnailUrl)
    }

    private var ownLookupKey: String {
        guard injectedSession == nil, ownSession != nil, let player, let song = player.currentSong else { return "" }
        return "\(song.videoId)|\(player.duration > 0)|\(settings.syncedLyrics)|\(settings.lyricsSources.count)"
    }

    /// The panel on its own does the player's lookup (the same inputs MainViewModel uses).
    private func loadOwnLookup() {
        guard injectedSession == nil, let session = ownSession, let player else { return }
        guard let song = player.currentSong else { return session.reset() }
        let durationMs = player.duration > 0 ? Int(player.duration * 1_000) : song.durationMillis
        session.load(
            LyricsTrack(videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
                        durationMs: durationMs, localFileURL: PlaybackSourceFactory.localFileURL(of: song)),
            preferences: LyricsPreferences(settings: settings)
        )
    }

    /// Tapping a line lands on it with the listener's offset applied, locking the lyric clock
    /// during the seek (~0.35 s or until AVPlayer's seek callback finishes) so stale timestamps
    /// never snap the highlight back to the previous line.
    private func seek(to lineTimeMs: Int) {
        guard let player else { return }
        let offset = settings.lyricsOffsetMs
        let target = LyricsOffset.seekTarget(lineTimeMs: lineTimeMs, offsetMs: offset)
        Haptics.shared.play(.select)
        let playingNow = player.isPlaying && !player.isBuffering
        let frameClock = clock
        let lockToken = frameClock.lockForSeek(positionMs: lineTimeMs, isPlaying: playingNow, duration: 0.35)
        player.seek(to: Double(target) / 1_000) { [weak player] finished in
            guard let player else { return }
            let isStillPlaying = player.isPlaying && !player.isBuffering
            let liveMs = LyricsOffset.adjustedPosition(positionMs: Int(player.engine.livePosition * 1_000), offsetMs: offset)
            let settledMs = (finished && abs(liveMs - lineTimeMs) <= 1_500) ? liveMs : lineTimeMs
            frameClock.endSeekLock(token: lockToken, actualPositionMs: settledMs, isPlaying: isStillPlaying)
        }
    }
}

/// Feeds the player's position reports into a lyric clock (the panel's and the strip's). Its own
/// view so the 4×-a-second position tick re-renders this and nothing else. It also hands the
/// clock a direct line to the player, so the clock can re-sync the moment frames resume instead
/// of waiting for the next report to come through SwiftUI.
struct LyricClockFeed: View {
    let player: PlayerController
    let clock: LyricFrameClock
    let offsetMs: Int
    let trackKey: String

    var body: some View {
        let position = LyricsOffset.adjustedPosition(positionMs: Int(player.position * 1_000), offsetMs: offsetMs)
        // Freeze lyric advancement while buffering so highlights never race ahead of decoded audio.
        let playing = player.isPlaying && !player.isBuffering
        Color.clear
            .onChange(of: trackKey, initial: true) {
                connect()
                clock.reset(positionMs: position, isPlaying: playing)
            }
            .onChange(of: position) { clock.report(positionMs: position, isPlaying: playing) }
            .onChange(of: playing) { clock.report(positionMs: position, isPlaying: playing) }
            .onChange(of: offsetMs) {
                connect()
                clock.reset(positionMs: position, isPlaying: playing)
            }
            .onAppear { connect() }
            .accessibilityHidden(true)
    }

    private func connect() {
        let offset = offsetMs
        clock.source = { [weak player] in
            guard let player else { return (0, false) }
            // Read `CMTimeGetSeconds(player.currentTime())` directly via `livePosition` so word
            // highlights stay tightly aligned to actual audio output with the listener's offset applied.
            let liveSeconds = player.engine.livePosition
            let posMs = LyricsOffset.adjustedPosition(positionMs: Int(liveSeconds * 1_000), offsetMs: offset)
            return (posMs, player.isPlaying && !player.isBuffering)
        }
    }
}

/// The panel proper, fed with plain values so it can be hosted without a player (tests, previews,
/// the debug screens).
struct LyricsPanelContent: View {
    let lines: [LyricLine]
    /// Romanized or translated copies of `lines`, index for index, drawn small under each line.
    let subLines: [LyricLine]?
    /// Whether the lookup for this track is still out.
    let looking: Bool
    let trackKey: String
    let clock: LyricFrameClock
    var initialPositionMs: Int = 0
    var centerOnInitialOpen: Bool = false
    let isPlaying: Bool
    let translation: LyricsTranslationController
    let onSeek: (Int) -> Void
    var onOpenSourceMenu: (() -> Void)? = nil

    @Environment(AppSettings.self) private var settings
    @Environment(\.lyricsPanelChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(LyricsShareController.self) private var share: LyricsShareController?
    @Environment(PlayerController.self) private var player: PlayerController?
    @State private var model = LyricsPanelModel()
    @State private var transientBanner: String?
    @State private var bannerDismissTask: Task<Void, Never>?

    var body: some View {
        let picking = share?.picking ?? false
        let showsDiscs = chrome.active && chrome.controlsOpen && !picking
        let statusBanner = currentStatusBanner
        ZStack(alignment: .bottom) {
            if lines.isEmpty {
                emptyState
            } else {
                LyricsList(
                    model: model,
                    subLines: subLines,
                    trackKey: trackKey,
                    clock: clock,
                    initialPositionMs: initialPositionMs,
                    centerOnInitialOpen: centerOnInitialOpen,
                    playing: isPlaying && chrome.active,
                    // Keep blurEnabled constant across Cover ↔ Lyrics transitions so bilingual
                    // rows never fire a mass 400 ms blur-radius re-animation while the entire
                    // composited panel fades out smoothly.
                    blurEnabled: settings.lyricsBlur && !settings.reduceDynamicBlur,
                    glowing: !reduceMotion && !settings.reduceDynamicBlur && settings.lyricsBlur,
                    rises: !systemReduceMotion,
                    reduceMotion: reduceMotion,
                    systemReduceMotion: systemReduceMotion,
                    particleTrigger: reduceMotion ? 0 : translation.transition,
                    translationRevision: translation.transition,
                    showsBottomDiscs: showsDiscs,
                    picking: picking,
                    picks: share?.picks ?? [],
                    canPick: share != nil,
                    onPick: { refused(share?.pick($0) ?? false) },
                    onToggle: { refused(share?.toggle($0) ?? false) },
                    onSeek: onSeek
                )
            }
            LyricsTranslationDiscs(
                translation: translation,
                hasLyrics: !lines.isEmpty,
                hasOffset: settings.lyricsOffsetMs != 0,
                shown: showsDiscs && !chrome.transitioning,
                statusBanner: statusBanner,
                onOpenSourceMenu: onOpenSourceMenu
            )
            .frame(height: 44)
            .padding(.horizontal, 4)
            .padding(.bottom, 6)
            // The bar arrives and leaves without a transition of its own: it is an instruction over
            // the words, and one that has to be legible the instant it is on.
            if let share, share.picking {
                LyricsPickBar(shareEnabled: share.canShare,
                              onCancel: { share.cancel() },
                              onShare: { share.share() })
            }
        }
        .onChange(of: lines, initial: true) {
            let effectivePos = clock.positionMs > 0 ? clock.positionMs : initialPositionMs
            if clock.positionMs == 0 && initialPositionMs > 0 {
                clock.reset(positionMs: initialPositionMs, isPlaying: isPlaying)
            }
            model.setLines(lines)
            model.update(positionMs: effectivePos, isPlaying: isPlaying)
        }
        .onChange(of: isPlaying) {
            model.update(positionMs: clock.positionMs, isPlaying: isPlaying)
        }
        .onChange(of: trackKey) { _, _ in
            clearTransientBanner()
        }
        .onChange(of: translation.showingTranslation) { _, showing in
            if showing { clearTransientBanner() }
        }
        .onChange(of: translation.notice) { _, notice in
            guard let notice else { return }
            showTransientBanner(for: notice.kind)
        }
        .onDisappear {
            bannerDismissTask?.cancel()
            bannerDismissTask = nil
        }
        .onAppear {
            let panel = model
            let frameClock = clock
            if clock.positionMs == 0 && initialPositionMs > 0 {
                clock.reset(positionMs: initialPositionMs, isPlaying: isPlaying)
            }
            clock.onTick = { [weak panel, weak frameClock] position in
                panel?.update(positionMs: position, isPlaying: frameClock?.isPlaying ?? false)
            }
            model.setLines(lines)
            model.update(positionMs: clock.positionMs > 0 ? clock.positionMs : initialPositionMs, isPlaying: isPlaying)
        }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.panel")
    }

    private var currentStatusBanner: LyricsTranslationStatusBanner? {
        if translation.translationState == .loading {
            return .loading("翻譯中…")
        }
        if let transientBanner {
            return .message(transientBanner)
        }
        return nil
    }

    private func showTransientBanner(for kind: LyricsTranslationController.Notice.Kind) {
        let text: String
        switch kind {
        case .alreadyInLanguage:
            text = "歌詞已是繁體中文"
        case .translationUnavailable:
            text = "暫時無法翻譯，請檢查網路"
        case .alreadyRomanized:
            text = L10n.lyricsAlreadyRomanized
        case .romanizationUnavailable:
            text = L10n.lyricsRomanizationUnavailable
        }
        bannerDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            transientBanner = text
        }
        bannerDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2_800))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if transientBanner == text { transientBanner = nil }
            }
        }
    }

    private func clearTransientBanner() {
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        if transientBanner != nil {
            withAnimation(.easeOut(duration: 0.18)) { transientBanner = nil }
        }
    }

    /// Either setting turns off the glow, the particles and the sub-lyric reveal. Only iOS's own
    /// Reduce Motion changes how the page moves: Android's "Reduce animation" leaves the scroll,
    /// fades, blur and scale running, and iOS's setting swaps the travel for a short ease.
    private var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }

    /// A line that will not fit on the card says so for itself, the way every other refusal in this
    /// player is worded (Android's `showMessage`). The bar is not the place to say it: it is two
    /// buttons over somebody's words, and a line that stays dim is the answer.
    private func refused(_ refused: Bool) {
        guard refused else { return }
        player?.notice = QueueNotice(message: L10n.lyricsSharePickLimit, symbol: nil)
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            // "None" is a finding, and only worth reporting once the lookup has come back with it.
            if looking {
                LyricsSkeleton()
                    .accessibilityHidden(true)
            } else {
                Text(L10n.noLyricsForTrack)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lyrics.empty")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { if !chrome.controlsOpen { chrome.onRevealControls() } }
    }
}

// MARK: - The list

/// The scrolling stack of lines, its auto-follow, and the hand-scroll hand-over.
private struct LyricsList: View {
    let model: LyricsPanelModel
    let subLines: [LyricLine]?
    let trackKey: String
    let clock: LyricFrameClock
    let initialPositionMs: Int
    let centerOnInitialOpen: Bool
    let playing: Bool
    let blurEnabled: Bool
    let glowing: Bool
    let rises: Bool
    let reduceMotion: Bool
    let systemReduceMotion: Bool
    let particleTrigger: Int
    let translationRevision: Int
    let showsBottomDiscs: Bool
    /// A pick is open: the page holds still, the lower-half tap stands down, and the rows light up
    /// rather than seek.
    let picking: Bool
    /// Which lines are chosen, as indices into the list.
    let picks: Set<Int>
    /// Whether this panel can turn picked lines into a card at all.
    let canPick: Bool
    let onPick: (Int) -> Void
    let onToggle: (Int) -> Void
    let onSeek: (Int) -> Void

    @Environment(\.lyricsPanelChrome) private var chrome
    @State private var viewportHeight: CGFloat = 0
    /// Keyed to the track, not the lines: toggling a translation replaces every line while the
    /// reader's place in the song is unchanged, and must not snap the page back to the top.
    @State private var placedTrack: String?
    /// Keeps the list invisible for the sub-frame before the non-animated jump lands on the active
    /// line so opening lyrics never flashes line 1 or scrolls down from the top.
    @State private var initialPlacementDone = false
    @State private var visibleRows: Set<Int> = []
    /// The page's journey to the playing line, for the rows that fan out behind it.
    @State private var fan = LyricFan()
    /// Where each row on screen sits in the list's frame. Plain storage, not state: it changes
    /// every scrolled frame and nothing is drawn from it.
    @State private var rowTops = RowTops()
    /// When the page's last move ends. Plain storage.
    @State private var followScroll = FollowScroll()
    /// When a line that landed mid-move gets its follow, once that move is over. A `.task(id:)`
    /// waits on it, so the wait dies with the panel and a cancelled wait skips the follow.
    @State private var catchUpAt: Date?
    /// The instrumental row standing open: the one the page is on. It opens and closes inside the
    /// page's own move, so the rows around it travel with the page.
    @State private var openGap: Int?
    @State private var scrollTravel: CGFloat = 0
    @State private var lastDragY: CGFloat?
    /// A lower-half tap that brought the controls back rather than seeking.
    @State private var tapRevealedAt: Date?
    /// Post-layout confirmation task for bilingual height changes; cancelled on track switch or disappear.
    @State private var reanchorTask: Task<Void, Never>?

    private static let space = "lyrics.list"

    /// Stable, unique identity per lyric row — strictly tied to `(track, lineIndex, timeMs)` and
    /// NEVER to mutable translated text, so inserting or toggling translations preserves row identity.
    private struct LyricRowID: Hashable {
        let track: String
        let index: Int
        let timeMs: Int
    }

    private struct TranslationSyncKey: Equatable {
        let track: String
        let hasSubLines: Bool
        let subLineCount: Int
        let subContentHash: Int
        let revision: Int
    }

    private func rowID(for index: Int) -> LyricRowID {
        let timeMs = model.lines.indices.contains(index) ? model.lines[index].timeMs : -1
        return LyricRowID(track: trackKey, index: index, timeMs: timeMs)
    }

    private var translationSyncKey: TranslationSyncKey {
        guard let subs = subLines, !subs.isEmpty else {
            return TranslationSyncKey(
                track: trackKey,
                hasSubLines: false,
                subLineCount: 0,
                subContentHash: 0,
                revision: translationRevision
            )
        }
        var hasher = Hasher()
        hasher.combine(subs.count)
        for line in subs {
            hasher.combine(line.text)
        }
        return TranslationSyncKey(
            track: trackKey,
            hasSubLines: true,
            subLineCount: subs.count,
            subContentHash: hasher.finalize(),
            revision: translationRevision
        )
    }

    private func isRowOnScreen(_ index: Int) -> Bool {
        if let top = rowTops.tops[index], viewportHeight > 0 {
            return top >= -80 && top <= viewportHeight + 80
        }
        return visibleRows.contains(index)
    }

    private func topVisibleRow() -> Int? {
        if !rowTops.tops.isEmpty {
            let candidates = rowTops.tops.filter { $0.value >= -24 }
            if let nearest = candidates.min(by: { abs($0.value - LyricsPanelMetrics.followTop) < abs($1.value - LyricsPanelMetrics.followTop) }) {
                return nearest.key
            }
            if let last = rowTops.tops.max(by: { $0.value < $1.value }) {
                return last.key
            }
        }
        return visibleRows.min()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // Full eager VStack (typical songs have 30-100 lines): eliminates LazyVStack's
                // off-screen row-height estimation drift when bilingual translations expand rows
                // above the currently playing line.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.lines.enumerated()), id: \.offset) { index, line in
                        let id = LyricRowID(track: trackKey, index: index, timeMs: line.timeMs)
                        row(index: index, line: line, proxy: proxy)
                            .modifier(LyricFanOut(
                                elapsedMs: fan.elapsedMs,
                                delta: fan.delta,
                                durationMs: fan.durationMs,
                                delayMs: LyricHandover.delayMs(
                                    behind: LyricHandover.behind(index: index, focus: model.focusLine, delta: fan.delta),
                                    durationMs: fan.durationMs
                                )
                            ))
                            .id(id)
                            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(Self.space)).minY }) { rowTops.tops[index] = $0 }
                            .onAppear { visibleRows.insert(index) }
                            .onDisappear {
                                visibleRows.remove(index)
                                rowTops.tops[index] = nil
                            }
                    }
                }
                .padding(.horizontal, max(chrome.bleed - LyricsPanelMetrics.glowRoom, 4) + 6)
                // Compact bottom tail clearance (~152 pt total with discs, ~76 pt fullscreen) so
                // scrolling to the end keeps the last original + translated line naturally in the
                // lower half above the 110 pt bottom fade & globe/translate lane without 2/3 void.
                .padding(.bottom, showsBottomDiscs ? 28 : 20)
                .animation(reduceMotion ? nil : LyricMotion.easing(milliseconds: 280), value: translationSyncKey)
            }
            .scrollBounceBehavior(.basedOnSize)
            // The followed line rests at this margin, whatever its height: see followAnchor.
            .contentMargins(.top, LyricsPanelMetrics.followTop, for: .scrollContent)
            .contentMargins(.bottom, showsBottomDiscs ? 124 : 56, for: .scrollContent)
            .coordinateSpace(name: Self.space)
            // Masked before bleeding out: a mask applied after the negative padding is sized to the
            // panel's own column, which shaved the bloom and every start-aligned line's first
            // letters, and knocked the platform-drawn lines off their frames.
            .mask(fadingEdges)
            .padding(.horizontal, -chrome.bleed)
            .opacity((!model.isSynced || initialPlacementDone) ? 1 : 0)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { viewportHeight = $0 }
            .modifier(ScrollInteractionTracking(model: model, onTravel: travel))
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                // With the controls away, the lower half of the page is the way to bring them back;
                // a tap there reveals instead of seeking (LyricsControlsGesture.kt). A pick has the
                // whole panel to itself: the transport must not surface under somebody choosing
                // lines.
                guard !chrome.controlsOpen, !picking, !model.isScrolling, value.location.y >= viewportHeight / 2 else { return }
                tapRevealedAt = Date()
                chrome.onRevealControls()
            })
            .onChange(of: followKey, initial: true) { follow(proxy) }
            .onChange(of: translationSyncKey) { _, _ in
                reanchorForTranslationChange(proxy)
            }
            .onChange(of: model.isScrolling) { _, scrolling in
                if scrolling {
                    reanchorTask?.cancel()
                    reanchorTask = nil
                }
                chrome.onScrollingChange(scrolling)
            }
            .onDisappear {
                reanchorTask?.cancel()
                reanchorTask = nil
            }
            .task(id: catchUpAt) {
                guard let wake = catchUpAt else { return }
                do { try await Task.sleep(for: .seconds(max(wake.timeIntervalSinceNow, 0))) } catch { return }
                catchUpAt = nil
                follow(proxy, catchingUp: true)
            }
            .task(id: BrowseTimer(browsing: model.browsing, scrolling: model.isScrolling, playing: playing)) {
                // Paused: freeze auto-scroll and keep the listener's exact position.
                // Playing: smoothly resume auto-centering ~2 seconds after manual scrolling stops.
                guard playing, model.browsing, !model.isScrolling else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, playing, !model.isScrolling {
                    model.browsing = false
                }
            }
        }
    }

    private struct BrowseTimer: Hashable {
        var browsing: Bool
        var scrolling: Bool
        var playing: Bool
    }

    private struct FollowKey: Equatable {
        var focus: Int
        var browsing: Bool
        var playing: Bool
        var picking: Bool
        var controlsOpen: Bool
        var active: Bool
        var track: String
        var height: CGFloat
    }

    private var followKey: FollowKey {
        FollowKey(focus: model.focusLine, browsing: model.browsing, playing: playing, picking: picking,
                  controlsOpen: chrome.controlsOpen, active: chrome.active, track: trackKey,
                  height: viewportHeight > 0 ? 1 : 0)
    }

    /// Keeps the line being sung at the top of the page, arriving on the run-up's own duration
    /// and curve so the move ends as the words start.
    private func follow(_ proxy: ScrollViewProxy, catchingUp: Bool = false) {
        if !model.isSynced {
            if !initialPlacementDone { initialPlacementDone = true }
            return
        }
        let effectivePosition = clock.positionMs > 0 ? clock.positionMs : initialPositionMs
        let rawFocus = model.focusLine
        let resolvedFocus: Int
        if model.lines.indices.contains(rawFocus) {
            resolvedFocus = rawFocus
        } else if placedTrack != trackKey, !model.lines.isEmpty {
            resolvedFocus = LyricFocus.activeRows(model.lines, positionMs: effectivePosition).first
                ?? model.lines.lastIndex(where: { $0.timeMs <= effectivePosition })
                ?? 0
        } else {
            resolvedFocus = rawFocus
        }
        let focus = resolvedFocus
        let gap = model.lines.indices.contains(focus) && model.lines[focus].isGap ? focus : nil
        guard chrome.active, model.isSynced, !model.browsing, !picking, model.lines.indices.contains(focus), viewportHeight > 0 else {
            if (model.browsing || picking), !initialPlacementDone {
                initialPlacementDone = true
            }
            // No move to ride on: the break still opens and closes, on its own.
            if gap != openGap { withAnimation(LyricMotion.settle) { openGap = gap } }
            return
        }
        // Freeze automatic scrolling while paused (preserve the listener's current position once
        // the track has been placed initially; explicit tap-to-seek scrolls directly in `seek`).
        if placedTrack == trackKey, !playing {
            if !initialPlacementDone { initialPlacementDone = true }
            if gap != openGap { withAnimation(LyricMotion.settle) { openGap = gap } }
            return
        }
        // First placement for this track (including tapping the single-line lyric strip): jump
        // immediately without animation to the exact currently sung line before revealing the list
        // so the user never sees line 1 flash or scroll down from the top.
        if placedTrack != trackKey {
            placedTrack = trackKey
            catchUpAt = nil
            if fan.elapsedMs != 0 { endFan(run: fan.run) }
            let openingAnchor: UnitPoint = centerOnInitialOpen ? UnitPoint(x: 0.5, y: 0.42) : LyricsPanelMetrics.followAnchor
            let targetRowID = rowID(for: focus)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                openGap = gap
                proxy.scrollTo(targetRowID, anchor: openingAnchor)
            }
            let targetTrack = trackKey
            Task { @MainActor in
                await Task.yield()
                guard placedTrack == targetTrack, model.lines.indices.contains(focus) else {
                    if !initialPlacementDone { initialPlacementDone = true }
                    return
                }
                var settle = Transaction()
                settle.disablesAnimations = true
                withTransaction(settle) {
                    proxy.scrollTo(rowID(for: focus), anchor: openingAnchor)
                    initialPlacementDone = true
                }
            }
            return
        }
        if !initialPlacementDone { initialPlacementDone = true }
        // An animated scrollTo issued while the last one is still running is lost: the page
        // finishes the old move and the sung line rests a row low. Android retargets
        // the running scroll; here a line that lands mid-move follows once that move is over. Only
        // a move on this track counts: a new track's first placement has no running move to wait for.
        let now = Date()
        if let left = followScroll.remaining(track: trackKey, now: now) {
            // A frame past the move's end.
            if catchUpAt == nil { catchUpAt = now.addingTimeInterval(left + 0.02) }
            return
        }
        // Moving now: a wait still under way is for a line this move already covers.
        if catchUpAt != nil { catchUpAt = nil }
        let runUp = LyricFocus.scrollLeadMs(model.lines, positionMs: clock.positionMs)
        let motion = LyricMotion.follow(
            placed: placedTrack == trackKey,
            systemReduceMotion: systemReduceMotion,
            rowOnScreen: isRowOnScreen(focus),
            leadMs: catchingUp
                ? LyricMotion.catchUpMs(lineStartMs: model.lines[focus].timeMs, positionMs: clock.positionMs, runUpMs: runUp)
                : runUp
        )
        placedTrack = trackKey
        followScroll.began(track: trackKey, now: now, duration: Double(motion.durationMs) / 1_000)
        // Only a glide fans the rows. Any other move (a new track's first placement, a seek, a
        // staged or short-eased move) drops a fan still running, or its rows keep the old offsets
        // through the new move.
        if case .glide = motion {} else if fan.elapsedMs != 0 { endFan(run: fan.run) }
        let targetRowID = rowID(for: focus)
        guard let animation = motion.animation else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                openGap = gap
                proxy.scrollTo(targetRowID, anchor: LyricsPanelMetrics.followAnchor)
            }
            return
        }
        // Started in the same turn as the scroll, so the rows and the page they trail share a clock.
        if case .glide(let milliseconds) = motion { startFan(to: focus, durationMs: milliseconds) }
        // The break's row opens or closes in the same transaction as the scroll. Changed
        // on its own clock, the rows around it jumped as it did, a move still running was cut short,
        // and the line after it, already at the top, was pulled up past it: a ScrollView keeps its
        // offset when a row above shrinks, where Android's list keeps the top line in place.
        withAnimation(animation) {
            openGap = gap
            proxy.scrollTo(targetRowID, anchor: LyricsPanelMetrics.followAnchor)
        }
    }

    /// Sets the rows after `focus` off behind the page. Android restarts the run when a newer line
    /// lands mid-move; here a move still under way just drops its offsets and the new one goes
    /// without them, which only a line shorter than the run-up reaches.
    private func startFan(to focus: Int, durationMs: Int) {
        let idle = fan.elapsedMs == 0
        // Onto a break, the row opening under the page pushes the rows behind it back down: they
        // barely move, and there is nothing to trail.
        guard idle, !model.lines[focus].isGap, let top = rowTops.tops[focus], abs(top - LyricsPanelMetrics.followTop) > 1 else {
            if !idle { endFan(run: fan.run) }
            return
        }
        let run = fan.run + 1
        let span = LyricHandover.spanMs(durationMs: durationMs)
        fan = LyricFan(run: run, delta: top - LyricsPanelMetrics.followTop, durationMs: durationMs, elapsedMs: 0)
        withAnimation(.linear(duration: span / 1_000), completionCriteria: .logicallyComplete) {
            fan.elapsedMs = span
        } completion: {
            endFan(run: run)
        }
    }

    /// Every row is back in its place by now, so dropping the offsets moves nothing.
    private func endFan(run: Int) {
        guard fan.run == run else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { fan = LyricFan(run: run) }
    }

    /// Reading on hides the player; coming back up brings it out again. Direction comes from the
    /// finger's own travel, and a change of mind starts the count over.
    private func travel(_ delta: CGFloat) {
        guard delta != 0 else { return }
        if scrollTravel != 0, (scrollTravel > 0) != (delta > 0) { scrollTravel = 0 }
        scrollTravel += delta
        if scrollTravel >= LyricsPanelMetrics.controlsScrollSlop {
            scrollTravel = 0
            chrome.onHideControls()
        } else if scrollTravel <= -LyricsPanelMetrics.controlsScrollSlop {
            scrollTravel = 0
            // A pick owns the panel: the transport must not surface under somebody choosing lines
            // (Android's `onReveal = { if (!picking) onRevealControls() }`).
            if !picking { chrome.onRevealControls() }
        }
    }

    private func resolveActiveRow() -> Int? {
        if model.isSynced {
            if model.lines.indices.contains(model.focusLine) {
                return model.focusLine
            }
            if model.lines.indices.contains(model.scrollLine) {
                return model.scrollLine
            }
            let posMs = clock.positionMs > 0 ? clock.positionMs : initialPositionMs
            if let active = LyricFocus.activeRows(model.lines, positionMs: posMs).first,
               model.lines.indices.contains(active) {
                return active
            }
            return model.lines.isEmpty ? nil : 0
        }
        return topVisibleRow()
    }

    /// Keeps the currently sung (or topmost visible) line locked cleanly to the focal anchor when
    /// AI translations finish loading or bilingual display is toggled. Runs on the next main-thread
    /// layout cycle (`DispatchQueue.main.async`) plus a quiet post-animation drift check, and
    /// strictly yields whenever the listener is manually scrolling or browsing.
    private func reanchorForTranslationChange(_ proxy: ScrollViewProxy) {
        reanchorTask?.cancel()
        reanchorTask = nil
        guard chrome.active, viewportHeight > 0, !picking, !model.browsing, !model.isScrolling else { return }
        guard resolveActiveRow() != nil else { return }

        catchUpAt = nil
        followScroll.reset()
        if fan.elapsedMs != 0 { endFan(run: fan.run) }

        let targetTrack = trackKey
        let shouldAnimate = !reduceMotion && !systemReduceMotion

        // Pass 1: Next main-thread run-loop cycle after VStack lays out the newly inserted/removed
        // bilingual rows — pulls the active line immediately back to `followAnchor`.
        DispatchQueue.main.async {
            guard trackKey == targetTrack,
                  chrome.active,
                  !picking,
                  !model.browsing,
                  !model.isScrolling,
                  let anchorRow = resolveActiveRow() else { return }
            let id = rowID(for: anchorRow)
            if shouldAnimate {
                withAnimation(LyricMotion.easing(milliseconds: 240)) {
                    proxy.scrollTo(id, anchor: LyricsPanelMetrics.followAnchor)
                }
            } else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(id, anchor: LyricsPanelMetrics.followAnchor)
                }
            }
        }

        // Pass 2: Quiet precision check right after the 280 ms row-height animation completes.
        // Only corrects if the live active line drifted > 4 pt from `followTop`.
        reanchorTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled,
                  trackKey == targetTrack,
                  chrome.active,
                  !picking,
                  !model.browsing,
                  !model.isScrolling,
                  let liveRow = resolveActiveRow() else { return }
            let drifted: Bool = {
                guard let top = rowTops.tops[liveRow] else { return true }
                return abs(top - LyricsPanelMetrics.followTop) > 4
            }()
            guard drifted else { return }
            let id = rowID(for: liveRow)
            var settle = Transaction()
            settle.disablesAnimations = true
            withTransaction(settle) {
                proxy.scrollTo(id, anchor: LyricsPanelMetrics.followAnchor)
            }
        }
    }

    private var fadingEdges: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: LyricsPanelMetrics.edgeFade)
            Color.black
            // Smooth bottom dissolve that reaches full transparency ABOVE the 54 pt floating
            // globe / translate button lane so lyrics never bleed behind the controls.
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black.opacity(0.42), location: 0.45),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: showsBottomDiscs ? 56 : 44)
            if showsBottomDiscs {
                Color.clear
                    .frame(height: 54)
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(index: Int, line: LyricLine, proxy: ScrollViewProxy) -> some View {
        let synced = model.isSynced
        if !synced && GeniusProvider.isSectionHeader(line.text) {
            LyricSectionHeader(text: line.text, first: index == 0)
        } else if !synced && line.isGap {
            Color.clear.frame(height: 14)
        } else {
            let offset = model.offset(of: index)
            let active = model.isActive(index)
            let alpha = LyricRowStyle.alpha(synced: synced, active: active, browsing: model.browsing, distance: offset)
            let blur = LyricRowStyle.blur(synced: synced, active: active, browsing: model.browsing, distance: offset, blurEnabled: blurEnabled)
            if line.isGap {
                LyricGapRow(
                    line: line,
                    until: model.lines.indices.contains(index + 1) ? model.lines[index + 1].timeMs : line.endMs,
                    open: openGap == index,
                    active: active,
                    alpha: alpha,
                    blur: blur,
                    clock: clock,
                    systemReduceMotion: systemReduceMotion,
                    picking: picking,
                    canSeek: synced,
                    onTap: { seek(index: index, line: line, proxy: proxy) }
                )
            } else {
                let focus = model.focusLine
                let matchedSub = Self.matchedSubLine(
                    at: index,
                    for: line,
                    in: subLines,
                    expectedCount: model.lines.count
                )
                LyricRow(
                    line: line,
                    sub: matchedSub,
                    active: active,
                    sung: offset < 0,
                    synced: synced,
                    alignEnd: model.isDuet && line.alignment == .end,
                    duet: model.isDuet,
                    browsing: model.browsing,
                    alpha: alpha,
                    blur: blur,
                    glowing: glowing,
                    rises: rises,
                    reduceMotion: reduceMotion,
                    systemReduceMotion: systemReduceMotion,
                    clock: clock,
                    // Only the rows in front of the reader get the particle pass.
                    particleTrigger: (synced ? abs(index - focus) <= 1 : index < 4) ? particleTrigger : 0,
                    picking: picking,
                    picked: picks.contains(index),
                    canPick: canPick,
                    onTap: { seek(index: index, line: line, proxy: proxy) },
                    onPick: { onPick(index) },
                    onToggle: { onToggle(index) }
                )
            }
        }
    }

    private func seek(index: Int, line: LyricLine, proxy: ScrollViewProxy) {
        guard model.isSynced else { return }
        // A lower-half tap that just brought the controls back isn't also a seek. The two
        // gestures end on the same touch, in either order, so the check waits a turn.
        DispatchQueue.main.async {
            if let revealed = tapRevealedAt, Date().timeIntervalSince(revealed) < 0.4 { return }
            catchUpAt = nil
            model.lockToLine(index)
            placedTrack = trackKey
            let gap = line.isGap ? index : nil
            if fan.elapsedMs != 0 { endFan(run: fan.run) }
            followScroll.began(track: trackKey, now: Date(), duration: 0.28)
            withAnimation(LyricMotion.easing(milliseconds: 280, reduceMotion: systemReduceMotion)) {
                openGap = gap
                proxy.scrollTo(rowID(for: index), anchor: LyricsPanelMetrics.followAnchor)
            }
            onSeek(line.timeMs)
        }
    }

    /// Strictly 1-to-1 lookup of a translated / romanized sub-line by exact original row index.
    /// Never borrows a translation from neighboring rows (`index ± N`): if the original row is an
    /// instrumental gap or the AI omitted this line, the row stays cleanly blank so subsequent
    /// lyrics can never shift out of sync.
    private static func matchedSubLine(
        at index: Int,
        for line: LyricLine,
        in subLines: [LyricLine]?,
        expectedCount: Int
    ) -> LyricLine? {
        guard !line.isGap,
              let subs = subLines,
              subs.count == expectedCount,
              subs.indices.contains(index) else { return nil }
        let direct = subs[index]
        let hasLead = !direct.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasBackground = !(direct.background?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return (hasLead || hasBackground) ? direct : nil
    }
}

/// Follows the reader's own scrolling: a drag starts a browse, and the finger's travel decides
/// whether the player's controls go away or come back. Only direct input counts — the panel
/// scrolls itself every time a line lands, and that is not somebody reading on.
private struct ScrollInteractionTracking: ViewModifier {
    let model: LyricsPanelModel
    let onTravel: (CGFloat) -> Void

    @State private var interacting = false
    @State private var lastOffset: CGFloat?
    @State private var lastDrag: CGFloat?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    interacting = phase == .interacting
                    if phase == .interacting, !model.browsing { model.browsing = true }
                    let scrolling = phase == .interacting || phase == .decelerating
                    if scrolling != model.isScrolling { model.isScrolling = scrolling }
                    if phase != .interacting { lastOffset = nil }
                }
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, offset in
                    guard interacting else { return }
                    if let lastOffset { onTravel(offset - lastOffset) }
                    lastOffset = offset
                }
        } else {
            // iOS 17 has no scroll phases; a simultaneous drag sees the same finger.
            content.simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if !model.browsing { model.browsing = true }
                        if !model.isScrolling { model.isScrolling = true }
                        if let lastDrag { onTravel(-(value.translation.height - lastDrag)) }
                        lastDrag = value.translation.height
                    }
                    .onEnded { _ in
                        lastDrag = nil
                        model.isScrolling = false
                    }
            )
        }
    }
}

// MARK: - Fan-out

/// One move of the page to a new line, as the rows behind it see it.
private struct LyricFan: Equatable {
    var run = 0
    /// How far the page is going.
    var delta: CGFloat = 0
    var durationMs = 0
    /// Milliseconds into the move: set to the move's span inside a linear animation, so the rows
    /// read it frame by frame without the list being rebuilt each time.
    var elapsedMs: Double = 0
}

/// When the page's last move ends, and which track's lines it was moving over.
final class FollowScroll {
    private var busyUntil: Date?
    private var busyTrack: String?

    /// Seconds until the page's move is over, or nil when it is free to take another. A move over
    /// another track's lines says nothing about this one's.
    func remaining(track: String, now: Date) -> TimeInterval? {
        guard busyTrack == track, let busy = busyUntil, now < busy else { return nil }
        return busy.timeIntervalSince(now)
    }

    func began(track: String, now: Date, duration: TimeInterval) {
        busyTrack = track
        busyUntil = now.addingTimeInterval(duration)
    }

    func reset() {
        busyTrack = nil
        busyUntil = nil
    }
}

private final class RowTops {
    var tops: [Int: CGFloat] = [:]
}

/// Holds a row back against the page's own scroll (Android: the row's `translationY`). The page has
/// already taken the row part of the way, so giving back what it has not earned yet leaves the row
/// trailing; a row with no delay reads nothing and sits exactly still against the list.
private struct LyricFanOut: GeometryEffect {
    var elapsedMs: Double
    let delta: CGFloat
    let durationMs: Int
    let delayMs: Double

    var animatableData: Double {
        get { elapsedMs }
        set { elapsedMs = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(
            translationX: 0,
            y: LyricHandover.shift(delta: delta, elapsedMs: elapsedMs, durationMs: durationMs, delayMs: delayMs)
        ))
    }
}

// MARK: - Rows

/// Dips under a finger the way a button does, and scales about the edge the line is written from.
private struct LyricRowButtonStyle: ButtonStyle {
    let active: Bool
    let alignEnd: Bool
    let systemReduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(LyricRowStyle.scale(pressed: configuration.isPressed, active: active), anchor: alignEnd ? .trailing : .leading)
            .animation(LyricMotion.easing(milliseconds: configuration.isPressed ? 120 : 400, reduceMotion: systemReduceMotion), value: configuration.isPressed)
            .animation(LyricMotion.easing(milliseconds: 400, reduceMotion: systemReduceMotion), value: active)
    }
}

/// The long press that starts a pick, or folds the line under the finger into one. Off where the
/// platform has no card to put the lines on, so a press that did nothing is never the only sign.
private struct LyricPickGesture: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.highPriorityGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in action() },
            including: enabled ? .all : .none
        )
    }
}

/// One line of the song: the lead, its translation or romanization, and the answering vocal
/// under it. They are one row — they scale and dim together, and tapping any of them seeks.
private struct LyricRow: View {
    let line: LyricLine
    let sub: LyricLine?
    let active: Bool
    let sung: Bool
    let synced: Bool
    let alignEnd: Bool
    let duet: Bool
    let browsing: Bool
    let alpha: Double
    let blur: CGFloat
    let glowing: Bool
    let rises: Bool
    /// Either Reduce setting: the sub-lyric reveal is switched off.
    let reduceMotion: Bool
    /// iOS's own: movement gives way to a short ease.
    let systemReduceMotion: Bool
    let clock: LyricFrameClock
    let particleTrigger: Int
    /// A pick is open: a tap chooses the line rather than seeking to it.
    let picking: Bool
    /// This line is one of the chosen ones, and says so on its own row.
    let picked: Bool
    /// Whether a long press can start a pick here at all.
    let canPick: Bool
    let onTap: () -> Void
    let onPick: () -> Void
    let onToggle: () -> Void

    var body: some View {
        let room = LyricsPanelMetrics.glowRoom
        let lead = synced ? LyricTypeface.synced : LyricTypeface.plain
        let subTypeface = synced ? LyricTypeface.sub : LyricTypeface.subPlain
        Button {
            if picking { onToggle() } else { onTap() }
        } label: {
            VStack(alignment: alignEnd ? .trailing : .leading, spacing: 0) {
                voice(line, typeface: lead, room: room, glow: active && glowing && !browsing ? LyricRowStyle.glowAlpha : 0)
                if let sub, !sub.text.isEmpty, sub.text.lyricDiffers(from: line.text) {
                    // Tightly tucked 4 pt below the lead text (10 pt lead bottom room - 6 pt tuck),
                    // aligned pixel-for-pixel with the lead line's leading edge, with comfortable
                    // paragraph breathing room (12 pt + next row's 10 pt room = 22 pt) below.
                    voice(sub, typeface: subTypeface, room: 0, glow: 0, particles: particleTrigger)
                        .padding(.horizontal, room)
                        .padding(.top, -LyricsPanelMetrics.subTuck)
                        .padding(.bottom, 12)
                        .opacity(LyricRowStyle.subAlpha)
                        .transition(subTransition)
                }
                if let backing = line.background {
                    voice(backing.withoutBracketPunctuation(), typeface: .backing, room: 0, glow: 0)
                        .padding(.horizontal, room)
                        .padding(.bottom, room)
                        .opacity(LyricRowStyle.backingAlpha)
                    if let subBacking = sub?.background, subBacking.text.lyricDiffers(from: backing.text) {
                        voice(subBacking.withoutBracketPunctuation(), typeface: .subBacking, room: 0, glow: 0)
                            .padding(.horizontal, room)
                            .padding(.top, -LyricsPanelMetrics.subTuck)
                            .padding(.bottom, 10)
                            .opacity(LyricRowStyle.backingAlpha * LyricRowStyle.subAlpha)
                            .transition(subTransition)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: alignEnd ? .trailing : .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(LyricRowButtonStyle(active: active, alignEnd: alignEnd, systemReduceMotion: systemReduceMotion))
        // The chosen lines are marked on the row itself rather than with a mark beside it: a lane
        // down the side would have to be reserved for every line whether or not anybody was picking,
        // and this panel is words from edge to edge. Everything else dims a little instead, so what
        // is picked is read against what isn't.
        .background(rowFill, in: RoundedRectangle(cornerRadius: 10))
        // Long-press is the way in: a list of words gives no sign that pressing one does anything
        // beyond seeking. Where a card cannot be made there is nothing to pick, and a long press that
        // did nothing would be the only sign of it — so the gesture is off there.
        .disabled(!synced && !picking)
        // Outside `.disabled`: plain (untimed) lyrics have no seek, but their lines are still picked.
        .modifier(LyricPickGesture(enabled: canPick, action: onPick))
        // The lane the other voice sings in, kept clear.
        .padding(.leading, duet && alignEnd ? LyricsPanelMetrics.duetLane : 0)
        .padding(.trailing, duet && !alignEnd ? LyricsPanelMetrics.duetLane : 0)
        .opacity(alpha)
        .blur(radius: blur)
        .animation(LyricMotion.easing(milliseconds: 400, reduceMotion: systemReduceMotion), value: alpha)
        .animation(LyricMotion.easing(milliseconds: 400, reduceMotion: systemReduceMotion), value: blur)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("lyrics.line")
        .accessibilityAddTraits(synced ? .isButton : .isStaticText)
        .accessibilityAddTraits(active ? .isSelected : [])
        // A chosen line is announced as chosen. The trait is taken by the line being sung, so the
        // pick says it in the value instead of sharing a word with playback.
        .accessibilityValue(picked ? L10n.selected : "")
    }

    private var rowFill: Color {
        if picked { return .white.opacity(0.16) }
        if picking { return .white.opacity(0.05) }
        return .clear
    }

    private var subTransition: AnyTransition {
        reduceMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -12)),
            removal: .opacity.animation(.easeOut(duration: 0.26))
        )
    }

    private var accessibilityText: String {
        [line.text, sub.map(\.text), line.background?.withoutBracketPunctuation().text]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Word-synced voices sweep; the rest light whole the moment they start, and hold back until
    /// then so a line-synced source agrees with a word-synced one about what "not yet" looks like.
    private func voice(_ voice: LyricLine, typeface: LyricTypeface, room: CGFloat, glow: CGFloat, particles: Int = 0) -> some View {
        let sweeps = voice.isWordSynced
        let dim = sweeps
            ? LyricRowStyle.tailAlpha(sung: sung)
            : LyricRowStyle.litAlpha(synced: synced, sung: sung, active: active)
        return ScaledLyricVoice(
            line: voice,
            style: LyricVoiceStyle(typeface: typeface, alignEnd: alignEnd, room: room, sweeps: sweeps, rises: rises, feather: active),
            dimAlpha: dim,
            glowAlpha: glow,
            clock: clock,
            particleTrigger: particles
        )
    }
}

/// ``LyricVoice`` at the reader's Dynamic Type size.
private struct ScaledLyricVoice: View {
    let line: LyricLine
    let style: LyricVoiceStyle
    let dimAlpha: Double
    let glowAlpha: CGFloat
    let clock: LyricFrameClock
    let particleTrigger: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        var scaled = style
        scaled.typeface = style.typeface.scaled(for: UIContentSizeCategory(dynamicTypeSize))
        return LyricVoice(line: line, style: scaled, dimAlpha: dimAlpha, glowAlpha: glowAlpha, clock: clock,
                          particleTrigger: particleTrigger)
    }
}

/// A break between verses, counted out rather than marked: three dots lighting in turn across the
/// interlude. The row opens as the page moves onto it and closes as the page moves off it, so the
/// list carries no hole through the verses either side.
///
/// Android opens it on its own stamp and closes it on the next line's, each after the page has
/// moved. Here it rides the page's move instead, a run-up earlier (see `LyricsList.follow`).
private struct LyricGapRow: View {
    let line: LyricLine
    let until: Int
    /// Whether the row stands open; animated by the transaction that changes it.
    let open: Bool
    let active: Bool
    let alpha: Double
    let blur: CGFloat
    let clock: LyricFrameClock
    let systemReduceMotion: Bool
    /// A pick is open: a stray tap in the silence must not jump the song.
    let picking: Bool
    /// Whether the source stamps its lines at all. A gap is nothing to pick, so it only ever seeks.
    let canSeek: Bool
    let onTap: () -> Void

    var body: some View {
        let swell: CGFloat = open ? 1 : 0
        let metrics = LyricsPanelMetrics.self
        Button(action: onTap) {
            TimelineView(.animation(paused: !active)) { _ in
                let span = max(until - line.timeMs, 1)
                let through = min(max(Double(clock.positionMs - line.timeMs) / Double(span), 0), 1)
                HStack(spacing: metrics.gapDotGap) {
                    ForEach(0..<3, id: \.self) { dot in
                        let lit = min(max(through * 3 - Double(dot), 0), 1)
                        Circle()
                            .fill(.white.opacity(metrics.gapDotRest + (1 - metrics.gapDotRest) * lit))
                            .frame(width: metrics.gapDotSize, height: metrics.gapDotSize)
                    }
                }
            }
            .padding(metrics.glowRoom)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(!canSeek || picking)
        // Only the brightness rides the row's own clock. The size and fade of opening are
        // `openGap`'s transaction's: a second curve on them fought it when `open` and `active`
        // flipped together (first placement, a seek).
        .animation(LyricMotion.easing(milliseconds: active ? 400 : 350, reduceMotion: systemReduceMotion)) { row in
            row.opacity(alpha).blur(radius: blur)
        }
        .scaleEffect(metrics.gapRestScale + (1 - metrics.gapRestScale) * swell, anchor: .leading)
        .opacity(swell)
        .frame(height: (metrics.gapRowHeight + metrics.gapRowSpacing) * swell, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityLabel(L10n.instrumental)
        // Open, not active: the row is laid out a run-up before the break starts.
        .accessibilityHidden(!open)
    }
}

/// A "[Chorus]"-style heading in plain (Genius) lyrics, drawn as a small chip.
private struct LyricSectionHeader: View {
    let text: String
    let first: Bool

    var body: some View {
        let title = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).trimmingCharacters(in: .whitespaces)
        Text(title.uppercased())
            .font(.system(size: 11.5, weight: .bold))
            .tracking(1.3)
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, LyricsPanelMetrics.glowRoom)
            .padding(.top, first ? 6 : 24)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Stands in for the lyrics while the lookup is out: the shape of the page they will fill, a
/// band of light crossing the whole column.
private struct LyricsSkeleton: View {
    /// One entry per line of the song, one fraction per row it wraps to.
    private static let blocks: [[CGFloat]] = [
        [0.97, 0.54],
        [0.92, 0.99, 0.41],
        [0.68],
        [0.95, 0.73],
        [0.89, 0.96, 0.37],
    ]
    private static let period: TimeInterval = 1.4

    var body: some View {
        GeometryReader { geometry in
            let column = geometry.size.width
            TimelineView(.animation) { timeline in
                let sweep = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                VStack(alignment: .leading, spacing: 35) {
                    ForEach(Self.blocks.indices, id: \.self) { block in
                        VStack(alignment: .leading, spacing: 15) {
                            ForEach(Self.blocks[block].indices, id: \.self) { row in
                                bar(width: column * Self.blocks[block][row], column: column, sweep: sweep)
                            }
                        }
                    }
                }
            }
        }
        .padding(.top, LyricsPanelMetrics.topPadding)
        // The page has more bars than a short panel has room for. They stay inside the panel,
        // fading out at its foot the way the lines do, rather than running on over the
        // scrubber, the transport and the volume row below it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: LyricsPanelMetrics.edgeFade)
            }
        }
    }

    /// Every bar sweeps against the column's width rather than its own, so one band crosses the page.
    private func bar(width: CGFloat, column: CGFloat, sweep: Double) -> some View {
        let band = column * 0.45
        let startX = -band + CGFloat(sweep) * (column + band * 2)
        return RoundedRectangle(cornerRadius: 4)
            .fill(.white.opacity(0.10))
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.26), .white.opacity(0.10)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: startX)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .frame(width: width, height: 26)
    }
}

// MARK: - Translate and romanize

/// Compact, low-interference status pill shown between the globe and translate discs while
/// translating or when reporting a brief notice (already Traditional Chinese / network failure).
private enum LyricsTranslationStatusBanner: Equatable {
    case loading(String)
    case message(String)
}

/// The source & offset globe disc at the leading corner and the bilingual translate disc at the
/// trailing corner, with clear space in between for optional low-interference status feedback.
private struct LyricsTranslationDiscs: View {
    let translation: LyricsTranslationController
    let hasLyrics: Bool
    let hasOffset: Bool
    let shown: Bool
    let statusBanner: LyricsTranslationStatusBanner?
    let onOpenSourceMenu: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            LyricsTranslationDisc(
                kind: .sourceMenu,
                state: .idle,
                showing: hasOffset,
                enabled: shown && onOpenSourceMenu != nil
            ) {
                Haptics.shared.play(.tap)
                onOpenSourceMenu?()
            }

            Spacer(minLength: 8)

            if let statusBanner {
                LyricsTranslationStatusPill(banner: statusBanner)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            Spacer(minLength: 8)

            // Translate sits flush to the trailing edge. Tap-to-fetch (cached in memory + Caches),
            // tap again for the original; already-Chinese or failures show a brief status pill.
            LyricsTranslationDisc(
                kind: .translate,
                state: translation.translationState,
                showing: translation.showingTranslation,
                enabled: shown && hasLyrics
            ) { toggle(translation.translationState) { translation.toggleTranslation() } }
        }
        .animation(.easeOut(duration: 0.2), value: statusBanner)
        .opacity(shown ? 1 : 0)
        .animation(shown ? .easeOut(duration: 0.18) : .easeOut(duration: 0.08), value: shown)
        .allowsHitTesting(shown)
        .onChange(of: readyCount) { old, new in
            if new > old { Haptics.shared.play(.toggleOn) }
        }
    }

    /// How many versions have come back, so arriving at one plays the "on" haptic.
    private var readyCount: Int {
        [translation.translationState, translation.romanizationState].filter {
            if case .ready = $0 { return true }
            return false
        }.count
    }

    private func toggle(_ state: LyricsTranslationController.State, _ action: () -> Void) {
        if case .ready = state { Haptics.shared.play(.select) } else if state != .loading { Haptics.shared.play(.tap) }
        action()
    }
}

/// Compact frosted status pill shown in the center gap between the globe and translate discs.
private struct LyricsTranslationStatusPill: View {
    let banner: LyricsTranslationStatusBanner

    var body: some View {
        HStack(spacing: 6) {
            switch banner {
            case .loading(let text):
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white.opacity(0.9))
                Text(text)
            case .message(let text):
                Text(text)
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.white.opacity(0.92))
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
        .allowsHitTesting(false)
        .environment(\.colorScheme, .dark)
    }
}

/// One frosted circular disc floated at the foot of the lyrics panel; a request in flight takes
/// the icon's place.
struct LyricsTranslationDisc: View {
    enum Kind {
        case translate
        case romanize
        case sourceMenu

        var symbol: String { self == .translate ? "translate" : "globe" }
    }

    let kind: Kind
    let state: LyricsTranslationController.State
    let showing: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let loading = state == .loading
        let accentActive = (kind == .translate && showing) || (kind == .sourceMenu && showing)
        let active = showing || loading
        let tint: Double = (!enabled || state == .sameLanguage) ? 0.42 : (active ? 1 : 0.9)
        let iconColor: Color = accentActive ? Color.black.opacity(0.88) : Color.white.opacity(tint)
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                Circle()
                    .fill(accentActive ? Color.white.opacity(0.92) : Color.black.opacity(0.46))
                Circle()
                    .strokeBorder(.white.opacity(accentActive ? 0.55 : 0.24), lineWidth: 0.8)
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(iconColor)
                } else {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(iconColor)
                }
            }
            .frame(width: 38, height: 38)
            .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
            .animation(.easeOut(duration: 0.2), value: active)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(label)
        .accessibilityIdentifier(accessibilityId)
    }

    private var accessibilityId: String {
        switch kind {
        case .translate: return "lyrics.translate"
        case .romanize: return "lyrics.romanize"
        case .sourceMenu: return "lyrics.sourceMenu"
        }
    }

    private var label: String {
        switch kind {
        case .sourceMenu: return "歌詞來源與時間微調"
        case .translate: return showing ? L10n.showOriginalLyrics : L10n.translateLyrics
        case .romanize: return showing ? L10n.showOriginalLyrics : L10n.romanizeLyrics
        }
    }
}
