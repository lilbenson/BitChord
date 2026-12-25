import BitChordCore
import SwiftUI

// Ports ui/components/MiniPlayer.kt: the frosted bar above the tab bar. Play/pause, next, a
// horizontal swipe to change track, and a tap that opens Now Playing.
//
// On iOS 26+, hosted inside `TabView.tabViewBottomAccessory` so `.tabBarMinimizeBehavior(.onScrollDown)`
// collapses the tab bar and mini player into a single inline glass row. When `isInline` is true
// (`tabViewBottomAccessoryPlacement == .inline`), the Next button hides and layout tightens so the
// artwork, song title/artist, and play/pause button stay clean and readable like Apple Music.

/// What a horizontal drag on the mini player does when it ends (Android's `miniPlayerTrackSwipe`):
/// left past the threshold is next, right is previous. Deciding on release means one long drag
/// never skips more than one track.
enum MiniPlayerSwipe: Hashable {
    case next
    case previous
    /// Past the threshold while a party host holds the controls: say so rather than skip.
    case blocked
    case none

    /// Android's `TRACK_SWIPE_THRESHOLD`.
    static let threshold: CGFloat = 72

    static func action(forTranslation dx: CGFloat, verticalTranslation dy: CGFloat = 0, locked: Bool, threshold: CGFloat = threshold) -> MiniPlayerSwipe {
        // A mostly vertical drag is someone scrolling the page behind the bar.
        guard abs(dx) > abs(dy) else { return .none }
        let crossed = dx <= -threshold || dx >= threshold
        if locked { return crossed ? .blocked : .none }
        if dx <= -threshold { return .next }
        if dx >= threshold { return .previous }
        return .none
    }
}

/// The mini player. Shown by the tab shell only while something is loaded.
struct MiniPlayer: View {
    let tab: AppTab
    /// True when placed inline inside the collapsed single-row bottom bar.
    var isInline: Bool = false
    /// Kept for call-site compatibility; when true omits outer horizontal gutter padding so the
    /// parent container controls exact horizontal placement during expand/collapse transitions.
    var usesSystemContainer: Bool = false

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings

    @State private var dragOffset: CGFloat = 0
    /// How far a pull has raised the bar (a rubber band on the finger's travel).
    @State private var lift: CGFloat = 0
    @State private var axis: PlayerDockMotion.MiniAxis?
    @State private var slop: (y: CGFloat, began: Date)?
    @State private var lastArtRect: CGRect = .zero
    /// True while the drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var dragging = false

    private var artworkSize: CGFloat {
        isInline ? 32 : 40
    }

    private var artworkCorner: CGFloat {
        isInline ? 6 : AppTheme.artCorner
    }

    var body: some View {
        if let song = player.currentSong {
            content(song)
        }
    }

    @ViewBuilder
    private func content(_ song: Song) -> some View {
        let shape = Capsule(style: .continuous)
        let playDim: CGFloat = isInline ? 32 : 36
        let nextDim: CGFloat = 34

        let isMV = song.isWidescreenMVCover
        // Fixed square safe area in the bottom-left of MiniPlayer so 1:1, portrait, and 16:9
        // covers all render via `.scaledToFit()` centered inside the same safe box and shrink
        // purely proportionally from full-screen without stretching or shifting the song title.
        let artBoxSize: CGFloat = artworkSize
        let effectiveCorner: CGFloat = isMV ? min(artworkCorner, 6) : artworkCorner

        let bar = HStack(spacing: isInline ? 8 : 10) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: effectiveCorner, preserveAspectRatio: true)
                .frame(width: artBoxSize, height: artBoxSize, alignment: .center)
                .opacity(router.nowPlaying.coversMiniArt ? 0 : 1)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                    guard rect.width > 0, rect.height > 0 else { return }
                    lastArtRect = rect
                    reportArt(rect)
                }
                .geometryGroup()

            // Isolated leading text group: truncates smoothly and clips within its own bounds
            // so it never collides with the trailing playback controls during width transitions.
            VStack(alignment: .leading, spacing: isInline ? 0 : 1) {
                HStack(spacing: 4) {
                    Text(song.title)
                        .font(isInline ? AppTheme.Typeface.bodySmall.weight(.semibold) : AppTheme.Typeface.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("miniPlayer.title")
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(song.artist)
                    .font(isInline ? .caption2 : AppTheme.Typeface.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("miniPlayer.artist")
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            .geometryGroup()
            .offset(x: dragOffset * 0.35)

            // Isolated trailing control group anchored strictly to the capsule's right edge.
            // High layout priority + fixed intrinsic width + geometryGroup() ensure Play/Pause
            // rides along the right edge smoothly and never lags over the song title on expand.
            HStack(spacing: 0) {
                playPauseButton(buttonDim: playDim, iconSize: isInline ? 17 : 20)
                nextButton(buttonDim: nextDim, iconSize: 19)
                    .frame(width: isInline ? 0 : nextDim, height: nextDim)
                    .opacity(isInline ? 0 : 1)
                    .allowsHitTesting(!isInline)
                    .accessibilityHidden(isInline)
                    .clipped()
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .geometryGroup()
        }
        .padding(.horizontal, isInline ? 10 : 12)
        .frame(maxWidth: .infinity)
        .frame(height: isInline ? 48 : 52)
        .geometryGroup()
        .overlay(alignment: .bottom) {
            MiniPlayerProgress()
                .padding(.horizontal, 22)
                .padding(.bottom, 1)
                .opacity(isInline ? 0 : 1)
        }
        .clipShape(shape)
        .background {
            FloatingChromeSurface(shape: shape, reduceBlur: settings.reduceDynamicBlur)
        }
        .contentShape(shape)
        .onTapGesture {
            if lastArtRect != .zero { reportArt(lastArtRect) }
            // Deliberately silent (Android): the sheet rising is its own confirmation.
            router.nowPlaying.open()
        }
        .gesture(drag)
        .onChange(of: dragging) { _, now in
            guard !now, let cancelled = axis else { return }
            cancelDrag(cancelled)
        }
        .onChange(of: tab) { _, _ in
            if !dragging && lift != 0 { lift = 0 }
            if lastArtRect != .zero { reportArt(lastArtRect) }
        }
        .offset(y: -lift)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
        .accessibilityAction(named: Text(L10n.nowPlaying)) { router.nowPlaying.open() }

        if usesSystemContainer {
            bar
        } else {
            bar
                .padding(.horizontal, AppTheme.gutter)
                .frame(maxWidth: AppTheme.floatingBarMaxWidth)
        }
    }

    private func reportArt(_ rect: CGRect) {
        let art = MiniArt(rect: rect, corner: artworkCorner)
        if usesSystemContainer {
            for eachTab in AppTab.allCases {
                router.nowPlaying.reportMiniArt(art, on: eachTab)
            }
        } else {
            router.nowPlaying.reportMiniArt(art, on: tab)
        }
    }

    @ViewBuilder
    private func playPauseButton(buttonDim: CGFloat, iconSize: CGFloat) -> some View {
        Group {
            if player.isBuffering && player.playWhenReady {
                ProgressView()
                    .frame(width: buttonDim, height: buttonDim)
                    .accessibilityIdentifier("miniPlayer.loading")
            } else {
                Button {
                    Haptics.shared.play(player.playWhenReady ? .pause : .resume)
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.playWhenReady ? AppSymbol.pause : AppSymbol.play)
                        .font(.system(size: iconSize, weight: .semibold))
                        .contentTransition(.identity)
                        .transaction { $0.animation = nil }
                        .frame(width: buttonDim, height: buttonDim)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.playWhenReady ? L10n.pause : L10n.play)
                .accessibilityIdentifier("miniPlayer.playPause")
            }
        }
        .transaction { $0.animation = nil }
    }

    private func nextButton(buttonDim: CGFloat, iconSize: CGFloat) -> some View {
        Button {
            Haptics.shared.play(.skipNext)
            player.next()
        } label: {
            Image(systemName: AppSymbol.next)
                .font(.system(size: iconSize, weight: .semibold))
                .frame(width: buttonDim, height: buttonDim)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.3 : 1)
        .accessibilityLabel(L10n.widgetNext)
        .accessibilityIdentifier("miniPlayer.next")
    }

    /// The finger is read in the window's space because the bar itself moves under it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                let dock = router.nowPlaying
                if axis == nil {
                    axis = PlayerDockMotion.miniAxis(value.translation, pullAllowed: dock.allowsPull)
                    slop = (value.translation.height, value.time)
                }
                switch axis {
                case .swipe:
                    dragOffset = value.translation.width
                case .pull:
                    dock.hold(offset: PlayerDockMotion.pullOffset(
                        value.translation.height, from: value.startLocation.y, travel: dock.travel))
                    lift = PlayerDockMotion.pullLift((slop?.y ?? 0) - value.translation.height)
                case .scroll, nil:
                    break
                }
            }
            .onEnded { value in
                defer { axis = nil; slop = nil }
                switch axis {
                case .swipe:
                    withAnimation(.spring(duration: 0.25)) { dragOffset = 0 }
                    perform(MiniPlayerSwipe.action(
                        forTranslation: value.translation.width,
                        verticalTranslation: value.translation.height,
                        locked: player.controlsLocked
                    ))
                case .pull:
                    endPull(value)
                case .scroll, nil:
                    break
                }
            }
    }

    /// The drag died without `onEnded`. A pull raised the cover and nobody released it.
    private func cancelDrag(_ cancelled: PlayerDockMotion.MiniAxis) {
        axis = nil
        slop = nil
        switch cancelled {
        case .pull:
            withAnimation(PlayerDockMotion.liftSpringBack) { lift = 0 }
            router.nowPlaying.abandonHold()
        case .swipe:
            withAnimation(.spring(duration: 0.25)) { dragOffset = 0 }
        case .scroll:
            break
        }
    }

    private func endPull(_ value: DragGesture.Value) {
        let dock = router.nowPlaying
        withAnimation(PlayerDockMotion.liftSpringBack) { lift = 0 }
        guard dock.isPresented else { return }
        let seconds = max(value.time.timeIntervalSince(slop?.began ?? value.time), 0.05)
        let release = PlayerDockMotion.pullRelease(
            offset: dock.travel * (1 - dock.fraction),
            travel: dock.travel,
            releaseVelocity: value.velocity.height,
            averageVelocity: (value.translation.height - (slop?.y ?? 0)) / seconds
        )
        if release.opens {
            dock.open(velocity: release.velocity)
        } else {
            dock.close(velocity: release.velocity)
        }
    }

    private func perform(_ action: MiniPlayerSwipe) {
        Self.perform(action, on: player)
    }

    /// Applies a swipe's outcome to the player (separate so tests can drive it).
    @MainActor
    static func perform(_ action: MiniPlayerSwipe, on player: PlayerController, haptics: Haptics? = nil) {
        let haptics = haptics ?? .shared
        switch action {
        case .next:
            haptics.play(.skipNext)
            player.next()
        case .previous:
            haptics.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .none:
            break
        }
    }
}

/// The thin progress line along the bottom of the mini player. Its own view so the four-times-a-
/// second position only redraws this, not the bar (PlayerConnection.kt's `PlaybackPosition`).
private struct MiniPlayerProgress: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let duration = player.duration
        let position = player.position
        let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
        GeometryReader { proxy in
            Capsule()
                .fill(Color.primary.opacity(0.55))
                .frame(width: proxy.size.width * fraction, height: 2)
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityIdentifier("miniPlayer.progress")
        .accessibilityLabel(L10n.nowPlaying)
        .accessibilityValue(String(format: "%.1f", position))
    }
}
