import BitChordCore
import Canvas
import ListenTogether
import Lyrics
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import Theming

/// The full player (ports ui/player/NowPlayingScreen.kt, PlayerControls.kt, PlayerDrawer.kt and
/// LandscapePlayer.kt).
///
/// Apple Music's Now Playing, closely: artwork that shrinks back while paused (or, with full-bleed
/// artwork on, the cover edge to edge dissolving into the backdrop), a hairline scrubber with the
/// quality badge between elapsed and remaining, oversized transport glyphs, the volume, and
/// lyrics / output / queue along the bottom. Lyrics and the queue open in place: the sleeve
/// collapses into a header and the panel takes its room. The backdrop is the artwork's own colours
/// as a mesh, crossfading on every track. A landscape window splits into two columns.
///
/// Swipe the artwork sideways to skip, down to close, up to open the queue.
struct NowPlayingScreen: View {
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings

    /// Handed the app's lyrics up front, so the first frame already shows what is loaded rather
    /// than a stand-in's loading state.
    @State private var model = NowPlayingModel(restoring: AppSettings.shared.lastPlayerScreen,
                                               lyrics: AppModel.current?.currentLyrics)
    /// The pick mode and the card it makes. Shared with the lyrics panel through the environment so
    /// the rows, the bar under them and the deck that stands down all read one state.
    @State private var lyricsShare = LyricsShareController()

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            ZStack {
                if let song = player.currentSong {
                    if NowPlayingLayout.isLandscape(proxy.size) {
                        LandscapePlayer(song: song, model: model, size: proxy.size, insets: proxy.safeAreaInsets)
                    } else {
                        PortraitPlayer(song: song, model: model, size: proxy.size, insets: proxy.safeAreaInsets,
                                       windowOrigin: proxy.frame(in: .global).origin)
                    }
                }
            }
            // The window is claimed above the stage's offset, because SwiftUI resolves a safe area
            // against where a view is drawn. The portrait player takes the insets as values and has
            // no safe area below this line: ignoring one from inside the offset re-laid the player
            // out as its sheet crossed the top inset, a one-frame jump of up to 27 pt in the artwork
            // and 9 pt in the title, wherever the finger was (measured from a screen recording). The landscape
            // player still reads them as padding, for now.
            .dockStage()
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        // Capped where the fixed-height strips (caption, lyric line, credits) still hold their text;
        // the sheets presented from here are outside the cap and scale fully.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.nowPlaying")
        .accessibilityAction(.escape) { router.nowPlaying.close() }
        .sheet(item: $model.sheet) { sheet in
            sheetContent(sheet)
        }
        .environment(model.lyrics)
        .environment(model.lyricsTranslation)
        .environment(lyricsShare)
        .onChange(of: router.sheet) { _, sheet in
            // A sheet the app asks for while the player is up (the song menu's "Add to playlist",
            // "Lyrics offset") would be presented under the player and never seen: it replaces the
            // player's own sheet instead, as it replaces the song menu everywhere else.
            guard let sheet else { return }
            router.sheet = nil
            model.sheet = .app(sheet)
        }
        .onChange(of: lyricsShare.request?.id) {
            // Share hands the passage over the moment it is confirmed: the sheet is drawn over the
            // panel, so backing out of it leaves the lyrics underneath exactly where they were.
            if lyricsShare.request != nil { model.sheet = .lyricsShare }
        }
        .onAppear {
            model.persistPane = { [settings] screen in settings.lastPlayerScreen = screen }
            router.nowPlaying.playerDidAppear()
        }
        // The lyrics were looked up when the track started (``CurrentTrackLyrics``, the app's);
        // the player only reads them, so reopening it finds them loaded.
        .onChange(of: ObjectIdentifier(app.currentLyrics), initial: true) {
            model.attachLyrics(app.currentLyrics)
        }
        .task(id: PlayerArtworkLoader.url(for: player.currentSong)) {
            await model.artwork.load(PlayerArtworkLoader.url(for: player.currentSong))
        }
        .task(id: meshKey) {
            let url = PlayerArtworkLoader.url(for: player.currentSong)
            if settings.legacyMeshGradient {
                await model.legacyPalette.load(url)
            } else {
                await model.mesh.load(url, trackID: player.currentSong?.videoId, artPixels: ArtworkSize.player)
            }
            await model.tint.load(url, artPixels: ArtworkSize.player)
        }
        .task(id: canvasKey) {
            // Keep MV covers WYSIWYG: never let an external Spotify/Apple Canvas clip overwrite
            // a track that stayed on its original MV artwork mid-playback.
            let allowCanvasForTrack = canvasAllowed && !(player.currentSong?.isVideo ?? false)
            await model.canvas.load(
                for: player.currentSong,
                allowed: allowCanvasForTrack,
                spotifyFirst: settings.prioritizeSpotifyCanvas,
                lookup: app.canvas
            )
        }
        .task {
            // The route half of the pipeline, for the output caption and sheet, while the player
            // is up; and the party's badge, which changes about twice a party.
            let follow = AudioOutputStatus.shared.followAudioSession()
            defer { follow.cancel() }
            while !Task.isCancelled {
                let state = await app.party.state
                let badge = PlayerPartyBadge(
                    inParty: state.inParty,
                    members: state.members.count,
                    hostFirstName: PlayerPartyBadge.firstName(of: state.members.first(where: \.isHost)?.displayName)
                )
                if badge != model.party { model.party = badge }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: player.currentSong?.id) {
            model.trackDidChange()
        }
        // Initial too: opened mid-track, the stream already playing is what an upgrade is judged
        // against. Isolated in a zero-size observer subview so lossless stream swaps never
        // re-evaluate the entire `NowPlayingScreen` root view tree.
        .background {
            PlayerStreamChangeObserver(model: model)
        }
        .onChange(of: model.panes.lyricsOpen, initial: true) { _, open in
            // Lyrics are read continuously: hold off the screen timeout while they're up.
            UIApplication.shared.isIdleTimerDisabled = open
            // A pick belongs to the panel and its bar: leaving the lyrics takes both away, and the
            // deck that stands down while picking comes back with the pane. Android gets the same
            // from its back handler, which is what a closed pane is here.
            if !open { lyricsShare.cancel() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.resetDismissState()
            router.nowPlaying.playerDidDisappear()
        }
        #if DEBUG
        .dockProbe()
        .task {
            // Screenshots and manual checks: `-nowPlayingOrientation landscape` turns the window
            // on its side (the simulator can't be rotated from the command line), and
            // `-nowPlayingNerdStats YES` / `-nowPlayingFullBleed NO` set those two switches.
            let arguments = UserDefaults.standard
            if arguments.object(forKey: "nowPlayingNerdStats") != nil {
                settings.showNerdStats = arguments.bool(forKey: "nowPlayingNerdStats")
            }
            if arguments.object(forKey: "nowPlayingFullBleed") != nil {
                settings.fullBleedArtwork = arguments.bool(forKey: "nowPlayingFullBleed")
            }
            guard arguments.string(forKey: "nowPlayingOrientation") == "landscape" else { return }
            try? await Task.sleep(for: .seconds(1))
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
            for window in scene.windows {
                var controller = window.rootViewController
                while let next = controller {
                    next.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = next.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        #endif
    }

    @ViewBuilder
    private func sheetContent(_ sheet: NowPlayingSheet) -> some View {
        switch sheet {
        case .output:
            AudioOutputSheet(
                accountName: app.accounts.activeProfile?.name,
                makePipeline: { AudioPipelineSheet.build(player: player, settings: settings) },
                isPlaying: player.isPlaying
            )
            .presentationDetents([.medium, .large])
            .presentationBackground(.ultraThinMaterial)
            .preferredColorScheme(.dark)
        case .pipeline:
            AudioPipelineSheet(pipeline: AudioPipelineSheet.build(player: player, settings: settings), isPlaying: player.isPlaying)
                .presentationDetents([.large])
                .presentationBackground(.ultraThinMaterial)
                .preferredColorScheme(.dark)
        case .songActions:
            if let song = player.currentSong {
                // The song menu knows it was opened from the player (the player is up and this is
                // its track) and adds the player's rows: versions, sleep timer, lyrics offset, log.
                SongActionsSheet(song: song)
                    .presentationDetents([.medium, .large])
            }
        case .lyricsProvider:
            LyricsProviderSheet()
                .environment(model.lyrics)
                .presentationDetents([.medium, .large])
        case .lyricsShare:
            if let request = lyricsShare.request {
                // Keyed to the passage: a second share is a new card, and the sheet's own state —
                // the picture, whether it is saved, whether it is a story — belongs to this one
                // (Android's `remember(request)`).
                LyricsShareSheet(request: request)
                    .id(request.id)
            }
        case .app(let sheet):
            SheetDestination(sheet: sheet)
        }
    }

    private var meshKey: String {
        "\(player.currentSong?.videoId ?? "")|\(player.currentSong?.thumbnailUrl ?? "")|\(settings.legacyMeshGradient)"
    }

    private var canvasAllowed: Bool {
        CanvasPolicy.isAllowed(animatedCanvas: settings.animatedCanvas, canvasOverCellular: settings.canvasOverCellular, network: app.network.status)
    }

    private var canvasKey: String {
        let song = player.currentSong
        return "\(song?.videoId ?? "")|\(song?.isVideo ?? false)|\(song?.albumName ?? "")|\(canvasAllowed)|\(settings.prioritizeSpotifyCanvas)"
    }
}

/// Zero-size observer isolating `player.currentStream` updates from `NowPlayingScreen.body`.
private struct PlayerStreamChangeObserver: View {
    let model: NowPlayingModel
    @Environment(PlayerController.self) private var player

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: player.currentStream, initial: true) { _, stream in
                model.streamDidChange(stream, entry: player.currentSong?.queueEntryId)
            }
    }
}

// MARK: - Portrait

/// Pre-computed deterministic layout frames for both Cover Mode and Lyrics/Queue Mode so the
/// single persistent ``AlbumArtworkView`` and the decoupled full-screen layers never wait for
/// preference keys or shift when ``PlayerDeck`` appears/hides.
private struct PortraitGeometryLayout: Equatable {
    let fullWidth: CGFloat
    let fullHeight: CGFloat
    let contentTopY: CGFloat
    let bottomPadding: CGFloat
    let deckHeight: CGFloat
    let deckTopGap: CGFloat
    let mainContentWidth: CGFloat
    let dynamicTopPad: CGFloat
    let coverRect: CGRect
    let thumbSize: CGSize
    let thumbRect: CGRect
    let isWidescreenMV: Bool
}

/// One tall column split into decoupled full-screen layers in a single `ZStack` with one
/// persistent ``AlbumArtworkView`` on top: Cover Mode and Lyrics/Queue Mode crossfade cleanly via
/// `opacity` + `allowsHitTesting`, while ``PlayerDeck`` lives in its own bottom-pinned layer so
/// showing or hiding controls can NEVER push credits or shift the artwork target frame.
private struct PortraitPlayer: View {
    let song: Song
    let model: NowPlayingModel
    let size: CGSize
    let insets: EdgeInsets
    let windowOrigin: CGPoint

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsShareController.self) private var lyricsShare: LyricsShareController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    @State private var deckBase: CGFloat = 260
    @State private var dragAxis: Axis?
    /// True while each drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var artworkDragging = false
    @GestureState private var dismissDragging = false

    private static let topStrip: CGFloat = 22
    /// Tighter horizontal margin for the portrait sleeve (~20 pt each side) so the artwork fills
    /// the display width cleanly while controls align right beneath it.
    private static let portraitArtGutter: CGFloat = 20
    private static let portraitControlGutter: CGFloat = 24

    var body: some View {
        let main = model.panes.pane == .main
        let moving = router.nowPlaying.isMoving
        let closing = router.nowPlaying.isClosing
        let hero = router.nowPlaying.isBanner(live: heroMode)
        let spread = self.spread
        let layout = computeLayout(spread: spread)
        let bannerHeight = layout.coverRect.maxY + NowPlayingLayout.artTitleGap / 2
        let deckShown = model.panes.deckShown(picking: lyricsShare?.picking ?? false)
        // Only hide lyrics during an active downward drag or closing flight — NEVER during the
        // open flight from MiniPlayer so reopening into Lyrics Mode renders immediately on frame 0.
        let lyricsDismissing = !main && (model.isDraggingToDismiss || closing)

        ZStack(alignment: .top) {
            // Unified composited player surface: backdrop, scrim, cover/lyrics layers, deck, and
            // grab handle share a single `.compositingGroup()` + `.dockFade()` over an opaque dark
            // base so collapsing from Lyrics Mode NEVER bleeds semi-transparent lyrics text over
            // the underlying playlist/home screen.
            ZStack(alignment: .top) {
                // Layer 0: GPU-isolated dynamic backdrop over opaque dark floor.
                PortraitBackdropView(
                    url: PlayerArtworkLoader.url(for: song),
                    trackKey: song.videoId,
                    main: main,
                    seam: hero ? bannerHeight : 0,
                    legacyMeshGradient: settings.legacyMeshGradient,
                    reduceDynamicBlur: settings.reduceDynamicBlur,
                    reduceMotion: reduceAnimation,
                    model: model,
                    palettes: app.palettes
                )
                .zIndex(0)

                topScrim(main: main)
                    .zIndex(2)

                // Layer 2: Fixed Full-Screen Cover Mode Layer (credits + static cover placeholder).
                coverModeLayer(layout: layout)
                    .opacity(main ? 1 : 0)
                    .animation(
                        (reduceAnimation || moving) ? nil : (main ? NowPlayingMotion.stagedIn : NowPlayingMotion.fastOut),
                        value: main
                    )
                    .allowsHitTesting(main && !model.isLyricsTapLocked)
                    .accessibilityHidden(!main)
                    .zIndex(3)

                // Layer 3: Fixed Full-Screen Lyrics / Queue Layer (header placeholder + scrollable content).
                // Pre-laid out and visible on frame 0 when reopening directly into Lyrics Mode;
                // swiftly fades out only while dismissing from Lyrics Mode so no translucent lyrics
                // text ghosts across the underlying page during sheet collapse.
                panelModeLayer(layout: layout, deckShown: deckShown)
                    .opacity((main || lyricsDismissing) ? 0 : 1)
                    .animation(
                        (reduceAnimation || (moving && !closing)) ? nil : ((main || lyricsDismissing) ? NowPlayingMotion.fastOut : NowPlayingMotion.stagedIn),
                        value: main || lyricsDismissing
                    )
                    .allowsHitTesting(!main && !model.isLyricsTapLocked)
                    .accessibilityHidden(main)
                    .zIndex(4)

                // Layer 4: Permanently-Mounted Bottom Control Deck Layer.
                PlayerDeck(song: song, model: model, spread: spread)
                    .frame(maxWidth: NowPlayingLayout.maxWidth)
                    .padding(.horizontal, Self.portraitControlGutter)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        guard height > 100 else { return }
                        let base = (height - spread).rounded()
                        if abs(base - deckBase) > 0.5 { deckBase = base }
                    }
                    .padding(.bottom, layout.bottomPadding)
                    .offset(y: deckShown ? 0 : (layout.deckHeight + layout.bottomPadding + 24))
                    .opacity(deckShown ? 1 : 0)
                    .animation((reduceAnimation || moving) ? nil : NowPlayingMotion.collapse, value: deckShown)
                    .allowsHitTesting(deckShown)
                    .accessibilityHidden(!deckShown)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .zIndex(5)

                // Layer 5: Persistent Grab Handle at top edge.
                PlayerTopStrip(
                    caption: nil,
                    captionVisible: main,
                    onCaption: openPlaybackOrigin,
                    onClose: { router.nowPlaying.close() }
                )
                .padding(.top, insets.top)
                .gesture(dismissDrag, including: main ? .subviews : .all)
                .zIndex(6)
            }
            .compositingGroup()
            .dockFade()
            .zIndex(1)

            DockEdgeShade()
                .zIndex(0.5)

            if hero, bannerHeight > 0 {
                PlayerHeroBanner(
                    image: artworkImage,
                    canvas: main ? model.canvas.canvas : nil,
                    isPlaying: player.isPlaying,
                    pausedForTransition: moving,
                    onCanvasRendered: { model.canvas.rendered = $0 },
                    onCanvasFrame: canvasFrameHandler(main: main)
                )
                .docked(
                    open: CGRect(x: 0, y: 0, width: layout.fullWidth, height: bannerHeight),
                    shape: ArtworkShape(corner: 0, castsShadow: false, dissolves: true)
                )
                .opacity(main ? 1 : 0)
                .animation((reduceAnimation || moving || !router.nowPlaying.isPresented) ? nil : NowPlayingMotion.collapse, value: main)
                .zIndex(router.nowPlaying.bannerOverPlayer ? 3 : 2)
            }

            // Layer 6: Single Persistent AlbumArtworkView (NEVER destroyed or rebuilt on switch).
            PersistentAlbumArtworkHost(
                song: song,
                model: model,
                main: main,
                hero: hero,
                targetRect: main ? layout.coverRect : layout.thumbRect,
                isWidescreenMV: layout.isWidescreenMV,
                reduceAnimation: reduceAnimation,
                onCanvasFrame: canvasFrameHandler(main: true)
            )
            .zIndex(10)
        }
        // Single unified Cover Mode gesture (horizontal skip + upward queue pull + container-wide
        // downward dismiss). Eliminates competing dual drag gestures that previously raced with
        // `PlayerDock.close()` and caused the cover to bounce back out after dismissing.
        .simultaneousGesture(artworkDrag(cover: layout.coverRect, hero: hero))
        .onChange(of: router.nowPlaying.isPresented) { _, presented in
            if !presented {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    dragAxis = nil
                }
                model.resetDismissState()
            }
        }
        .onChange(of: heroMode, initial: true) { _, now in
            router.nowPlaying.reportBanner(now)
        }
        .onChange(of: router.nowPlaying.isMoving) { _, moving in
            if moving { router.nowPlaying.reportBanner(heroMode) }
        }
        .task(id: model.lyricsControlsIdleKey) {
            await model.hideLyricsControlsWhenIdle()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            if UIAccessibility.isVoiceOverRunning { model.setLyricsControls(open: true) }
        }
        .onChange(of: artworkDragging) { _, now in
            if !now { cancelArtworkDrag() }
        }
        .onChange(of: dismissDragging) { _, now in
            if !now {
                model.endDismissDrag()
                if router.nowPlaying.isPresented && !router.nowPlaying.isClosing {
                    router.nowPlaying.abandonHold(settlingOpen: true)
                }
            }
        }
        .onChange(of: model.artwork.loaded, initial: true) { _, loaded in
            model.hero.settle(artworkLoaded: loaded, canvasRendered: model.canvas.rendered)
        }
        .onChange(of: model.canvas.rendered, initial: true) { _, rendered in
            model.hero.settle(artworkLoaded: model.artwork.loaded, canvasRendered: rendered)
        }
    }

    // MARK: Pre-Computed Deterministic Geometry

    private func computeLayout(spread: CGFloat) -> PortraitGeometryLayout {
        let fullWidth = size.width + insets.leading + insets.trailing
        let fullHeight = size.height + insets.top + insets.bottom
        let contentTopY = insets.top + Self.topStrip
        let bottomPadding = max(insets.bottom, 12) + 8
        let deckHeight = deckBase + spread
        let deckTopGap = PlayerDeck.portraitBandGap(spread: spread)

        let columnWidth = min(fullWidth, NowPlayingLayout.maxWidth)
        let columnLeadingX = (fullWidth - columnWidth) / 2
        let mainContentWidth = max(columnWidth - Self.portraitArtGutter * 2, NowPlayingLayout.thumbSize)

        let minTopPad: CGFloat = 6
        let minGap = portraitArtTitleGap
        let mainRegionHeight = max(
            fullHeight - contentTopY - bottomPadding - deckHeight - deckTopGap,
            NowPlayingLayout.thumbSize + minGap + NowPlayingLayout.headerHeight + minTopPad
        )
        let availableForArt = max(
            mainRegionHeight - minTopPad - minGap - NowPlayingLayout.headerHeight,
            NowPlayingLayout.thumbSize
        )

        let image = artworkImage
        let isMV = PlayerArtworkLoader.isWidescreenMVCover(
            song: song,
            urlString: model.artwork.url?.absoluteString ?? song.thumbnailUrl,
            image: image
        )
        let controlInset = max(Self.portraitControlGutter - Self.portraitArtGutter, 0)
        let effectiveMaxWidth = isMV
            ? max(mainContentWidth - controlInset * 2, NowPlayingLayout.thumbSize)
            : mainContentWidth
        let artSize = PlayerArtworkLoader.fittedSize(
            for: image,
            maxWidth: effectiveMaxWidth,
            maxHeight: min(portraitArtCap, availableForArt),
            minSide: NowPlayingLayout.thumbSize,
            urlString: model.artwork.url?.absoluteString ?? song.thumbnailUrl,
            song: song
        )
        let spare = max(availableForArt - artSize.height, 0)
        let dynamicTopPad = minTopPad + spare * 0.42
        let coverRect = CGRect(
            x: (fullWidth - artSize.width) / 2,
            y: contentTopY + dynamicTopPad,
            width: artSize.width,
            height: artSize.height
        )

        let thumbSize: CGSize = {
            if song.isWidescreenMVCover {
                let w = (NowPlayingLayout.thumbSize * 1.38).rounded()
                return CGSize(width: w, height: (w * 9.0 / 16.0).rounded())
            }
            if let img = image, img.size.width > 0, img.size.height > 0 {
                let natural = img.size.width / img.size.height
                if natural < 0.90 {
                    let h = NowPlayingLayout.thumbSize
                    let w = max((h * min(max(natural, 0.56), 0.90)).rounded(), 28)
                    return CGSize(width: w, height: h)
                }
                if natural > 1.12 {
                    let w = NowPlayingLayout.thumbSize
                    let h = max((w / min(natural, 1.80)).rounded(), 28)
                    return CGSize(width: w, height: h)
                }
            }
            return CGSize(width: NowPlayingLayout.thumbSize, height: NowPlayingLayout.thumbSize)
        }()
        let panelHeaderTopY = contentTopY + 8
        let thumbLeadingX: CGFloat = layoutDirection == .rightToLeft
            ? (columnLeadingX + columnWidth - NowPlayingLayout.gutter - thumbSize.width)
            : (columnLeadingX + NowPlayingLayout.gutter)
        let thumbRect = CGRect(
            x: thumbLeadingX,
            y: panelHeaderTopY + (NowPlayingLayout.headerHeight - thumbSize.height) / 2,
            width: thumbSize.width,
            height: thumbSize.height
        )

        return PortraitGeometryLayout(
            fullWidth: fullWidth,
            fullHeight: fullHeight,
            contentTopY: contentTopY,
            bottomPadding: bottomPadding,
            deckHeight: deckHeight,
            deckTopGap: deckTopGap,
            mainContentWidth: mainContentWidth,
            dynamicTopPad: dynamicTopPad,
            coverRect: coverRect,
            thumbSize: thumbSize,
            thumbRect: thumbRect,
            isWidescreenMV: isMV
        )
    }

    private var heroMode: Bool {
        model.hero.isHero(
            fullBleedArtwork: false,
            fillsWindow: NowPlayingLayout.fillsWindow(width: size.width),
            artworkLoaded: model.artwork.loaded || artworkImage != nil,
            canvasRendered: model.canvas.rendered
        )
    }

    /// Dynamic artwork height ceiling (~49% of safe-area height) so the sleeve reaches full
    /// `width - 40 pt` on modern iPhones while still leaving balanced room for the lower controls.
    private var portraitArtCap: CGFloat {
        size.height * 0.49
    }

    /// Minimum gap between the enlarged artwork and the credits row beneath it.
    private var portraitArtTitleGap: CGFloat {
        min(max(size.height * 0.036, 22), 34)
    }

    /// Extra vertical room distributed evenly across credits ↔ lyric/scrubber ↔ transport ↔ volume
    /// ↔ actions on taller displays so every control band shifts down cleanly with equal spacing.
    private var spread: CGFloat {
        let width = min(size.width - Self.portraitArtGutter * 2, NowPlayingLayout.maxWidth)
        let middle = size.height - Self.topStrip - deckBase - 16 - max(insets.bottom, 12) - 8 + insets.bottom
        let block = 6 + portraitArtTitleGap + NowPlayingLayout.headerHeight
        let wantArt = min(width, portraitArtCap, max(middle - block, NowPlayingLayout.thumbSize))
        let slack = max(middle - wantArt - block, 0)
        // Spread contributes 0.36 above the deck (credits ↔ lyric/scrubber) + 1.00 inside the deck.
        return (min(slack / 1.36, 24) / 2).rounded(.down) * 2
    }

    // MARK: Backdrop

    private func topScrim(main: Bool) -> some View {
        let luminance = model.tint.topBandLuminance(for: PlayerArtworkLoader.url(for: song))
        let base = StatusBarContrast.topBandScrimAlpha(artworkLuminance: luminance)
        let alpha = main ? base : max(base, 0.4)
        let stops = (0..<8).map { index -> Gradient.Stop in
            let progress = Double(index) / 7
            return Gradient.Stop(color: .black.opacity(alpha * pow(1 - progress, 1.5)), location: progress)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: insets.top + Self.topStrip)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.3), value: alpha)
    }

    private var reduceAnimation: Bool { reduceMotion || settings.reduceAnimation }

    // MARK: Fixed Full-Screen Cover Mode Layer

    private func coverModeLayer(layout: PortraitGeometryLayout) -> some View {
        VStack(spacing: 0) {
            Spacer().frame(height: layout.dynamicTopPad)
            // Static transparent placeholder — actual artwork is drawn by the single persistent
            // `AlbumArtworkView` at `.zIndex(10)` using the exact same `layout.coverRect`.
            Color.clear
                .frame(width: layout.coverRect.width, height: layout.coverRect.height)
                .overlay(alignment: .bottom) { skipHint(side: min(layout.coverRect.width, layout.coverRect.height)) }
                .frame(maxWidth: .infinity, alignment: .center)
            Spacer(minLength: portraitArtTitleGap)
            PlayerCredits(song: song, model: model, pauseMarquee: model.isPaneTransitioning)
                .padding(.horizontal, max(Self.portraitControlGutter - Self.portraitArtGutter, 0))
                .compositingGroup()
        }
        .padding(.horizontal, Self.portraitArtGutter)
        .frame(maxWidth: NowPlayingLayout.maxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .padding(.top, layout.contentTopY)
        .padding(.bottom, layout.bottomPadding + layout.deckHeight + layout.deckTopGap)
    }

    /// Shared pre-decoded cover image (zero disk I/O during animation frames).
    private var artworkImage: UIImage? {
        model.artwork.sharedImage(for: song)
    }

    /// A glyph under the sleeve that fades in with the drag to say which way a release would skip.
    @ViewBuilder
    private func skipHint(side: CGFloat) -> some View {
        let travel = abs(model.swipeTranslation)
        if travel > 1 {
            let towardsNext = PlayerSkipSwipe.outcome(translation: model.swipeTranslation > 0 ? PlayerSkipSwipe.threshold : -PlayerSkipSwipe.threshold,
                                                controlsLocked: false, rightToLeft: layoutDirection == .rightToLeft) == .next
            let enabled = towardsNext ? player.hasNext : player.hasPrevious
            Image(systemName: towardsNext ? "forward.fill" : "backward.fill")
                .font(.footnote)
                .foregroundStyle(.white)
                .opacity(min(travel / PlayerSkipSwipe.threshold, 1) * (enabled ? 0.85 : 0.3))
                .offset(y: NowPlayingLayout.artTitleGap / 2 + 8)
                .accessibilityHidden(true)
        }
    }

    // MARK: Fixed Full-Screen Lyrics / Queue Layer

    private func panelModeLayer(layout: PortraitGeometryLayout, deckShown: Bool) -> some View {
        let bottomInset = layout.bottomPadding + (deckShown ? (layout.deckHeight + layout.deckTopGap) : 0)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Static transparent placeholder aligned pixel-for-pixel with `layout.thumbRect`.
                Color.clear
                    .frame(width: layout.thumbSize.width, height: layout.thumbSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture { model.showMain() }
                    .accessibilityElement()
                    .accessibilityLabel(L10n.nowPlaying)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { model.showMain() }
                    .accessibilityIdentifier("nowPlaying.thumbnail")
                PlayerCredits(song: song, model: model, compact: true, pauseMarquee: model.isPaneTransitioning)
                    .compositingGroup()
            }
            .frame(height: NowPlayingLayout.headerHeight)
            .padding(.top, 8)
            .contentShape(Rectangle())
            .gesture(dismissDrag)

            Group {
                if model.panes.lyricsOpen {
                    LyricsPanel(centerOnInitialOpen: model.lyricsOpenedFromStrip)
                        .environment(\.lyricsPanelChrome, model.lyricsPanelChrome)
                } else if model.panes.queueOpen {
                    QueuePanel()
                        .padding(.top, 8)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mask { Rectangle().padding(.horizontal, -NowPlayingLayout.gutter) }
            .compositingGroup()
        }
        .padding(.horizontal, NowPlayingLayout.gutter)
        .frame(maxWidth: NowPlayingLayout.maxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, layout.contentTopY)
        .padding(.bottom, bottomInset)
        .animation(reduceAnimation ? nil : NowPlayingMotion.collapse, value: deckShown)
    }

    // MARK: Gestures

    /// Unified Cover Mode gesture: sideways skips (the sleeve follows, damped); down closes the
    /// player (immediately locking `isDraggingToDismiss` so touch-up never accidentally opens
    /// Lyrics Mode); up pulls the queue in. Mounted once at the container level so only a single
    /// gesture recognizer ever drives `router.nowPlaying`.
    private func artworkDrag(cover: CGRect, hero: Bool) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($artworkDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard router.nowPlaying.isPresented,
                      !router.nowPlaying.isClosing,
                      !dismissDragging,
                      model.panes.pane == .main,
                      !model.scrub.scrubbing,
                      !model.volumeDragging else { return }
                if dragAxis == nil {
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    if dy > 12 && dy > dx * 1.15 {
                        dragAxis = .vertical
                    } else if dx > 12 && dx >= dy {
                        // The stage extends under the safe area. Only gate horizontal
                        // starts, keeping the dock's vertical gestures in global coordinates.
                        let scale: CGFloat = hero ? 1 : CGFloat(PlayerArtworkPose.portraitScale(isPlaying: player.playWhenReady))
                        let sleeve = cover.insetBy(dx: cover.width * (1 - scale) / 2,
                                                   dy: cover.height * (1 - scale) / 2)
                            .offsetBy(dx: windowOrigin.x - insets.leading, dy: windowOrigin.y - insets.top)
                        guard sleeve.contains(value.startLocation) else { return }
                        dragAxis = .horizontal
                    } else {
                        return
                    }
                }
                switch dragAxis {
                case .horizontal:
                    model.swipeTranslation = value.translation.width
                case .vertical:
                    if value.translation.height > 12 && abs(value.translation.height) > abs(value.translation.width) {
                        model.beginDismissDrag()
                        router.nowPlaying.hold(offset: max(reach(value), 0))
                        model.queuePull = 0
                    } else if value.translation.height > 0 {
                        router.nowPlaying.hold(offset: max(reach(value), 0))
                        model.queuePull = 0
                    } else {
                        router.nowPlaying.hold(offset: 0)
                        model.queuePull = min(-value.translation.height / queueTravel, 1)
                    }
                case nil:
                    break
                }
            }
            .onEnded { value in
                guard let axis = dragAxis else { return }
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { dragAxis = nil }
                guard router.nowPlaying.isPresented, !router.nowPlaying.isClosing else {
                    model.resetDismissState()
                    return
                }
                switch axis {
                case .horizontal:
                    endSwipe(value.translation.width)
                case .vertical:
                    if model.isDraggingToDismiss || value.translation.height > 12 {
                        model.endDismissDrag()
                    }
                    endVertical(value)
                }
            }
    }

    /// The handle strip and the collapsed header: down closes the player; nothing else.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dismissDragging) { _, state, _ in state = true }
            .onChanged { value in
                guard router.nowPlaying.isPresented, !router.nowPlaying.isClosing else { return }
                if value.translation.height > 12 && abs(value.translation.height) > abs(value.translation.width) {
                    model.beginDismissDrag()
                }
                router.nowPlaying.hold(offset: max(reach(value), 0))
            }
            .onEnded { value in
                guard router.nowPlaying.isPresented, !router.nowPlaying.isClosing else {
                    model.resetDismissState()
                    return
                }
                model.endDismissDrag()
                if PlayerVerticalDrag.outcome(translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height, queueTravel: 0) == .dismiss {
                    router.nowPlaying.close(velocity: value.velocity.height)
                } else {
                    router.nowPlaying.open(velocity: value.velocity.height)
                }
            }
    }

    private func reach(_ value: DragGesture.Value) -> CGFloat {
        let dock = router.nowPlaying
        return PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
    }

    private func cancelArtworkDrag() {
        guard dragAxis != nil else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { dragAxis = nil }
        if !router.nowPlaying.isPresented || router.nowPlaying.isClosing {
            model.resetDismissState()
            return
        }
        if model.isDraggingToDismiss {
            model.endDismissDrag()
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            model.swipeTranslation = 0
            model.queuePull = 0
        }
        router.nowPlaying.abandonHold(settlingOpen: true)
    }

    private var queueTravel: CGFloat {
        max(computeLayout(spread: spread).coverRect.height - NowPlayingLayout.thumbSize, 1)
    }

    private func endSwipe(_ translation: CGFloat) {
        let outcome = PlayerSkipSwipe.outcome(
            translation: translation,
            controlsLocked: player.controlsLocked,
            rightToLeft: layoutDirection == .rightToLeft
        )
        switch outcome {
        case .next:
            Haptics.shared.play(.skipNext)
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { model.swipeTranslation = 0 }
            player.next()
        case .previous:
            Haptics.shared.play(.skipPrevious)
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { model.swipeTranslation = 0 }
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { model.swipeTranslation = 0 }
        case .none:
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { model.swipeTranslation = 0 }
        }
    }

    private func endVertical(_ value: DragGesture.Value) {
        switch PlayerVerticalDrag.outcome(translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height, queueTravel: queueTravel) {
        case .dismiss:
            router.nowPlaying.close(velocity: value.velocity.height)
        case .openQueue:
            Haptics.shared.play(.expand)
            model.toggleQueue()
            withAnimation(NowPlayingMotion.collapse) {
                model.queuePull = 0
            }
        case .none:
            router.nowPlaying.open(velocity: value.velocity.height)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.queuePull = 0 }
        }
    }

    // MARK: Actions

    private func openPlaybackOrigin() {
        PlayerPlaybackOrigin.open(song: song, player: player, router: router, model: model)
    }

    private func canvasFrameHandler(main: Bool) -> ((ArtworkPixels) -> Void)? {
        guard main, !settings.legacyMeshGradient else { return nil }
        let mesh = model.mesh
        return { frame in Task { await mesh.receiveCanvasFrame(frame) } }
    }
}

// MARK: - GPU-isolated Backdrop & Single Persistent AlbumArtworkView

/// Isolated backdrop subview rasterized onto a GPU backing layer (`.drawingGroup()`) so high-
/// frequency playback updates and Cover ↔ Lyrics layout transitions never re-evaluate or stall
/// the mesh gradient and full-cover blur layers.
private struct PortraitBackdropView: View {
    let url: URL?
    let trackKey: String
    let main: Bool
    let seam: CGFloat
    let legacyMeshGradient: Bool
    let reduceDynamicBlur: Bool
    let reduceMotion: Bool
    let model: NowPlayingModel
    let palettes: ArtworkPaletteCache

    var body: some View {
        ZStack {
            // Solid opaque dark base ensures collapsing the player sheet from Lyrics Mode never
            // allows translucent lyrics text to ghost onto the underlying screen.
            Color.black
            ArtworkMeshBackdropStyle.fallback.color
            if legacyMeshGradient {
                PlayerLegacyMeshBackdrop(palette: model.legacyPalette.palette, trackKey: trackKey, reduceMotion: reduceMotion)
            } else {
                PlayerMeshBackdrop(
                    mesh: model.mesh.currentMesh(for: url),
                    seam: seam,
                    reduceBlur: reduceDynamicBlur,
                    reduceMotion: reduceMotion
                )
            }
            PlayerArtworkBlurBackdrop(url: url, palettes: palettes)
                .opacity(main ? 0 : 1)
                .animation(NowPlayingMotion.collapse, value: main)
        }
        .compositingGroup()
        .drawingGroup()
    }
}

/// Hosts the single permanently-mounted ``AlbumArtworkView`` in the outermost `ZStack`, isolating
/// `PlayerController` / `NowPlayingModel` observations from the rest of ``PortraitPlayer``.
private struct PersistentAlbumArtworkHost: View {
    let song: Song
    let model: NowPlayingModel
    let main: Bool
    let hero: Bool
    let targetRect: CGRect
    let isWidescreenMV: Bool
    let reduceAnimation: Bool
    let onCanvasFrame: ((ArtworkPixels) -> Void)?

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @State private var settledTrackKey: String = ""

    var body: some View {
        let trackKey = song.queueEntryId ?? song.videoId
        let isTrackSwitch = !settledTrackKey.isEmpty && settledTrackKey != trackKey
        let isPresented = router.nowPlaying.isPresented
        let image = model.artwork.sharedImage(for: song)
        let pose = main && !hero ? ArtworkPose(
            scale: PlayerArtworkPose.portraitScale(isPlaying: player.playWhenReady),
            offset: CGSize(width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation), height: -model.queuePull * 36)
        ) : .rest
        let suppressAnimations = reduceAnimation || !isPresented || router.nowPlaying.isMoving || isTrackSwitch
        let transitionMode: AlbumArtworkView.TransitionMode = {
            if suppressAnimations {
                return .none
            }
            return model.isPaneTransitioning ? .collapse : .aspectMorph
        }()

        AlbumArtworkView(
            image: image,
            imageURL: model.artwork.url,
            canvas: main && !song.isVideo ? model.canvas.canvas : nil,
            isPlaying: player.isPlaying,
            pausedForTransition: router.nowPlaying.isMoving || model.isPaneTransitioning,
            preserveAspectRatio: main,
            isWidescreenMV: isWidescreenMV,
            targetRect: targetRect,
            cornerRadius: main ? 12 : 6,
            castsShadow: image != nil,
            pose: pose,
            hiddenForHero: !isPresented || (main && hero),
            transitionMode: transitionMode,
            suppressAnimations: suppressAnimations,
            onCanvasRendered: { model.canvas.rendered = $0 },
            onCanvasFrame: onCanvasFrame
        )
        .equatable()
        .onChange(of: trackKey, initial: true) { _, next in
            settledTrackKey = next
        }
        .allowsHitTesting(false)
    }
}

/// Atomically interpolates `(midX, midY)`, `(width, height)`, `cornerRadius`, and `scale`
/// on a single animation curve before passing the geometry into `.docked(...)`. Because center
/// coordinates and dimensions advance in lockstep, expanding from the top-left Lyrics thumbnail
/// back to the centered Cover never drifts left mid-zoom.
private struct AnimatedDockedArtwork: ViewModifier, Animatable {
    var midX: CGFloat
    var midY: CGFloat
    var width: CGFloat
    var height: CGFloat
    var corner: CGFloat
    var scale: CGFloat
    let castsShadow: Bool
    let offset: CGSize

    typealias AnimatableData = AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>
    >

    var animatableData: AnimatableData {
        get {
            AnimatablePair(
                AnimatablePair(midX, midY),
                AnimatablePair(AnimatablePair(width, height), AnimatablePair(corner, scale))
            )
        }
        set {
            midX = newValue.first.first
            midY = newValue.first.second
            width = newValue.second.first.first
            height = newValue.second.first.second
            corner = newValue.second.second.first
            scale = newValue.second.second.second
        }
    }

    func body(content: Content) -> some View {
        let safeW = max(width, 1)
        let safeH = max(height, 1)
        let rect = CGRect(x: midX - safeW / 2, y: midY - safeH / 2, width: safeW, height: safeH)
        content.docked(
            open: rect,
            shape: ArtworkShape(corner: max(corner, 0), castsShadow: castsShadow),
            pose: ArtworkPose(scale: scale, offset: offset)
        )
    }
}

/// Single persistent `Equatable` album artwork view driven directly by pre-computed `targetRect`
/// and `cornerRadius` (zero `matchedGeometryEffect`, never destroyed on Cover ↔ Lyrics switch).
private struct AlbumArtworkView: View, Equatable {
    enum TransitionMode: Equatable {
        case none
        case collapse
        case aspectMorph

        var animation: Animation? {
            switch self {
            case .none: return nil
            case .collapse: return NowPlayingMotion.collapse
            case .aspectMorph: return NowPlayingMotion.aspectMorph
            }
        }
    }

    private struct GeometryKey: Equatable {
        let rect: CGRect
        let corner: CGFloat
        let scale: CGFloat
    }

    let image: UIImage?
    let imageURL: URL?
    let canvas: CanvasArtwork?
    let isPlaying: Bool
    let pausedForTransition: Bool
    let preserveAspectRatio: Bool
    let isWidescreenMV: Bool
    let targetRect: CGRect
    let cornerRadius: CGFloat
    let castsShadow: Bool
    let pose: ArtworkPose
    let hiddenForHero: Bool
    let transitionMode: TransitionMode
    let suppressAnimations: Bool
    let onCanvasRendered: (Bool) -> Void
    let onCanvasFrame: ((ArtworkPixels) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.image === rhs.image
            && lhs.imageURL == rhs.imageURL
            && lhs.canvas == rhs.canvas
            && lhs.isPlaying == rhs.isPlaying
            && lhs.pausedForTransition == rhs.pausedForTransition
            && lhs.preserveAspectRatio == rhs.preserveAspectRatio
            && lhs.isWidescreenMV == rhs.isWidescreenMV
            && lhs.targetRect == rhs.targetRect
            && lhs.cornerRadius == rhs.cornerRadius
            && lhs.castsShadow == rhs.castsShadow
            && lhs.pose == rhs.pose
            && lhs.hiddenForHero == rhs.hiddenForHero
            && lhs.transitionMode == rhs.transitionMode
            && lhs.suppressAnimations == rhs.suppressAnimations
    }

    var body: some View {
        let geometryAnimation = suppressAnimations ? nil : transitionMode.animation
        let geometryKey = GeometryKey(rect: targetRect, corner: cornerRadius, scale: pose.scale)
        PlayerSleeve(
            image: image,
            imageURL: imageURL,
            canvas: canvas,
            isPlaying: isPlaying,
            pausedForTransition: pausedForTransition,
            preserveAspectRatio: preserveAspectRatio,
            isWidescreenMV: isWidescreenMV,
            onCanvasRendered: onCanvasRendered,
            onCanvasFrame: onCanvasFrame
        )
        .equatable()
        .modifier(
            AnimatedDockedArtwork(
                midX: targetRect.midX,
                midY: targetRect.midY,
                width: targetRect.width,
                height: targetRect.height,
                corner: cornerRadius,
                scale: pose.scale,
                castsShadow: castsShadow,
                offset: pose.offset
            )
        )
        .opacity(hiddenForHero ? 0 : 1)
        // Single unified spring drives center position, size, corner radius, and pause scale in
        // lockstep; completely suppressed during dock flights, track switches, and post-dismiss.
        .animation(geometryAnimation, value: geometryKey)
        .transaction { if suppressAnimations { $0.animation = nil } }
    }
}
