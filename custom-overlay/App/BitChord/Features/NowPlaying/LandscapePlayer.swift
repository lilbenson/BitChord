import BitChordCore
import PlaybackQueue
import SwiftUI

/// The player in a landscape window — a phone on its side, or a tablet (ports
/// ui/player/LandscapePlayer.kt).
///
/// Two columns of equal width. The left one holds only the square sleeve, sized as large as the
/// safe area allows and aligned toward the centre gap (Apple Music's landscape proportions). The
/// right one holds the active pane — the credits, deck and bottom action row in `.main`, or the
/// lyrics / queue panel with the action row anchored beneath it. Nothing is drawn twice and nothing
/// moves between columns. The whole screen stands on one blurred copy of the cover: there is no
/// artwork edge here for a mesh to continue from.
struct LandscapePlayer: View {
    let song: Song
    let model: NowPlayingModel
    let size: CGSize
    var insets: EdgeInsets = EdgeInsets()

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.layoutDirection) private var layoutDirection
    /// True while the player's drag is alive. SwiftUI resets it even when the system cancels the
    /// drag and `onEnded` never runs.
    @GestureState private var dragging = false
    @GestureState private var swiping = false
    @State private var backgroundAxis: Axis?
    @State private var sleeveAxis: Axis?

    /// The widest the two columns get between them; lyrics are read down, not across.
    static let maxWidth: CGFloat = 1160

    var body: some View {
        let compact = size.height < NowPlayingLayout.landscapeCompactHeight
        let outerGutter: CGFloat = compact ? 20 : 32
        let columnGap: CGFloat = compact ? 24 : 32
        ZStack(alignment: .top) {
            PlayerArtworkBlurBackdrop(url: PlayerArtworkLoader.url(for: song), palettes: app.palettes)
                .drawingGroup()
                .dockFade()
            HStack(spacing: columnGap) {
                // Pure artwork column: adapts to the cover's natural aspect ratio (square, portrait,
                // or 16:9 MV) inside 96% column width × 88% safe-area height with zero cropping.
                GeometryReader { geo in
                    let cover = model.artwork.sharedImage(for: song)
                    let artSize = PlayerArtworkLoader.fittedSize(
                        for: cover,
                        maxWidth: geo.size.width * 0.96,
                        maxHeight: geo.size.height * 0.88,
                        minSide: NowPlayingLayout.thumbSize,
                        urlString: model.artwork.url?.absoluteString ?? song.thumbnailUrl,
                        song: song
                    )
                    sleeve(size: artSize)
                        .animation(NowPlayingMotion.aspectMorph, value: artSize)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())

                ZStack {
                    switch model.panes.pane {
                    case .main:
                        mainPane(compact: compact)
                            .transition(.opacity)
                    case .lyrics:
                        VStack(spacing: compact ? 8 : 12) {
                            LyricsPanel(centerOnInitialOpen: model.lyricsOpenedFromStrip)
                            PlayerActions(song: song, model: model, showsOutputCaption: false)
                        }
                        .frame(maxWidth: NowPlayingLayout.maxWidth, maxHeight: .infinity)
                        .transition(
                            model.lyricsOpenedFromStrip
                                ? .asymmetric(
                                    insertion: .opacity
                                        .combined(with: .scale(scale: 0.88, anchor: .leading))
                                        .combined(with: .offset(y: 36)),
                                    removal: .opacity.animation(.easeIn(duration: 0.14))
                                )
                                : .asymmetric(
                                    insertion: .opacity.animation(.easeOut(duration: 0.24).delay(0.08)),
                                    removal: .opacity.animation(.easeIn(duration: 0.14))
                                )
                        )
                    case .queue:
                        VStack(spacing: compact ? 8 : 12) {
                            QueuePanel()
                            PlayerActions(song: song, model: model, showsOutputCaption: false)
                        }
                        .frame(maxWidth: NowPlayingLayout.maxWidth, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(NowPlayingMotion.collapse, value: model.panes.pane)
            }
            .padding(.horizontal, outerGutter)
            .frame(maxWidth: Self.maxWidth)
            .padding(.top, insets.top + (compact ? 18 : 20))
            .padding(.bottom, insets.bottom + (compact ? 8 : 14))
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            .dockFade()

            Button {
                router.nowPlaying.close()
            } label: {
                Capsule()
                    .fill(Color.white.opacity(0.7))
                    .frame(width: 38, height: 5)
                    .frame(width: 88, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, insets.top + 2)
            .accessibilityLabel(L10n.close)
            .accessibilityIdentifier("nowPlaying.close")
            .dockFade()

            DockEdgeShade()
                .ignoresSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .overlayPreferenceValue(ArtworkSlotKey.self) { slots in
            artworkOverlay(slots)
        }
        .gesture(backgroundDismissDrag)
        .onChange(of: dragging) { _, now in
            if !now {
                backgroundAxis = nil
                router.nowPlaying.abandonHold(settlingOpen: true)
            }
        }
        .onChange(of: swiping) { _, now in
            if !now {
                sleeveAxis = nil
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
                router.nowPlaying.abandonHold(settlingOpen: true)
            }
        }
    }

    /// Background vertical pull-down dismiss gesture: locks to downward vertical motion only so
    /// right-column horizontal sliders and lyrics/queue scroll views stay completely unobstructed.
    private var backgroundDismissDrag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                if backgroundAxis == nil {
                    let dx = abs(value.translation.width)
                    let dy = value.translation.height
                    backgroundAxis = (dy > 0 && dy > dx) ? .vertical : .horizontal
                }
                guard backgroundAxis == .vertical else { return }
                let dock = router.nowPlaying
                let reach = PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
                dock.hold(offset: max(reach, 0))
            }
            .onEnded { value in
                defer { backgroundAxis = nil }
                guard backgroundAxis == .vertical else { return }
                if shouldDismissLandscape(value) {
                    router.nowPlaying.close(velocity: value.velocity.height)
                } else {
                    router.nowPlaying.open(velocity: value.velocity.height)
                }
            }
    }

    /// Landscape windows are much shorter (~390pt on iPhone), so scale the dismiss threshold
    /// proportionally (~22% of height, clamped 72..120pt) and accept a brisk downward flick.
    private func shouldDismissLandscape(_ value: DragGesture.Value) -> Bool {
        let dy = value.translation.height
        let dx = abs(value.translation.width)
        guard dy > 0, dy > dx else { return false }
        let threshold = min(max(size.height * 0.22, 72), 120)
        return dy >= threshold
            || value.predictedEndTranslation.height >= threshold * 2.0
            || value.velocity.height >= 450
    }

    /// The sleeve's place: this column's square, the same in every state. The artwork itself is
    /// drawn by ``artworkOverlay``: the still cover with the clip over it, which keeps playing
    /// whichever pane is up. With a panel up, tapping it is the way back.
    /// Sideways drags skip tracks; downward drags dismiss the full-screen player like Apple Music.
    private func sleeve(size: CGSize) -> some View {
        let panelOpen = model.panes.panelOpen
        return Color.clear
            .frame(width: size.width, height: size.height)
            .artworkSlot(.landscape)
            .contentShape(Rectangle())
            .onTapGesture {
                if panelOpen { withAnimation(NowPlayingMotion.collapse) { model.panes.showMain() } }
            }
            .gesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .updating($swiping) { _, state, _ in state = true }
                    .onChanged { value in
                        if sleeveAxis == nil {
                            sleeveAxis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical
                        }
                        switch sleeveAxis {
                        case .horizontal:
                            model.swipeTranslation = value.translation.width
                        case .vertical:
                            let dock = router.nowPlaying
                            let reach = PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
                            dock.hold(offset: value.translation.height > 0 ? max(reach, 0) : 0)
                        case nil:
                            break
                        }
                    }
                    .onEnded { value in
                        defer { sleeveAxis = nil }
                        switch sleeveAxis {
                        case .horizontal:
                            switch PlayerSkipSwipe.outcome(translation: model.swipeTranslation, controlsLocked: player.controlsLocked, rightToLeft: layoutDirection == .rightToLeft) {
                            case .next:
                                Haptics.shared.play(.skipNext)
                                player.next()
                            case .previous:
                                Haptics.shared.play(.skipPrevious)
                                player.previous()
                            case .blocked:
                                player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
                            case .none:
                                break
                            }
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
                        case .vertical:
                            if shouldDismissLandscape(value) {
                                router.nowPlaying.close(velocity: value.velocity.height)
                            } else {
                                router.nowPlaying.open(velocity: value.velocity.height)
                            }
                        case nil:
                            break
                        }
                    }
            )
            .accessibilityIdentifier("nowPlaying.landscapeArtwork")
    }

    /// The sleeve, once, above the player and outside its fade, and the stats on its foot. Paused,
    /// scrubbing and playing are its three settled poses.
    private func artworkOverlay(_ slots: [ArtworkSlot]) -> some View {
        GeometryReader { proxy in
            if let slot = slots.last(where: { $0.surface == .landscape }) {
                let rect = proxy[slot.bounds]
                let image = model.artwork.sharedImage(for: song)
                let pose = ArtworkPose(
                    scale: PlayerArtworkPose.landscapeScale(isPlaying: player.playWhenReady, scrubbing: model.scrub.scrubbing),
                    offset: CGSize(width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation), height: 0)
                )
                ZStack {
                    let isWidescreenMV = PlayerArtworkLoader.isWidescreenMVCover(
                        song: song,
                        urlString: model.artwork.url?.absoluteString ?? song.thumbnailUrl,
                        image: image
                    )
                    PlayerSleeve(
                        image: image,
                        imageURL: model.artwork.url,
                        canvas: song.isVideo ? nil : model.canvas.canvas,
                        isPlaying: player.isPlaying,
                        pausedForTransition: router.nowPlaying.isMoving,
                        preserveAspectRatio: true,
                        isWidescreenMV: isWidescreenMV,
                        onCanvasRendered: { model.canvas.rendered = $0 }
                    )
                    .docked(open: rect, shape: ArtworkShape(corner: 12, castsShadow: image != nil), pose: pose)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: player.playWhenReady)
                    .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.5), value: model.scrub.scrubbing)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// The credits, scrubber, transport, volume and bottom actions grouped tightly and centred
    /// vertically in the right column so their top and bottom align visually with the large cover
    /// opposite them (Apple Music's landscape proportions). No "Playing from …" line: not rendered
    /// at all, so a stored hideSongStatus=false from an older install can't bring it back.
    private func mainPane(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PlayerCredits(song: song, model: model, staticTitle: true)
            Spacer().frame(height: compact ? 8 : 12)
            PlayerDeck(
                song: song,
                model: model,
                showsActions: false,
                compact: compact,
                distributed: false,
                transportSpacing: compact ? 44 : 50
            )
            Spacer().frame(height: compact ? 12 : 18)
            PlayerActions(song: song, model: model, showsOutputCaption: false)
        }
        .frame(maxWidth: NowPlayingLayout.maxWidth)
        .frame(maxHeight: .infinity, alignment: .center)
    }
}
