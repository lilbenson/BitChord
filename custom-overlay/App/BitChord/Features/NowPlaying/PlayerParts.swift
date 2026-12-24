import BitChordCore
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import SwiftUI

// The pieces both layouts of the player share: the "Playing from" strip, the credits with the like
// and menu discs, the menu itself, and the deck of controls under the artwork.

// MARK: - Caption

extension PlaybackOrigin {
    /// "Played by …", "Playing … Radio", "Playing from …".
    var caption: String {
        switch self {
        case .playedBy(let name): return L10n.playedBy(name)
        case .radio(let name): return L10n.playingRadio(name)
        case .playingFrom(let name): return L10n.playingFrom(name)
        }
    }
}

/// The grab handle — the promise that the player closes downwards — and under it where the music
/// is playing from.
struct PlayerTopStrip: View {
    var caption: String?
    var captionVisible = true
    var onCaption: () -> Void
    var onClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Button(action: onClose) {
                Capsule()
                    .fill(Color.white.opacity(0.7))
                    .frame(width: 38, height: 5)
                    .shadow(color: .black.opacity(0.25), radius: 2)
                    .frame(width: 88, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.close)
            .accessibilityIdentifier("nowPlaying.close")
            if let caption, captionVisible {
                Button(action: onCaption) {
                    Text(caption)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                        .lineLimit(1)
                        .padding(.horizontal, NowPlayingLayout.gutter)
                }
                .buttonStyle(.plain)
                .padding(.top, 15)
                .transition(.opacity)
                .accessibilityIdentifier("nowPlaying.playingFrom")
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: caption == nil ? 22 : 34, alignment: .top)
    }
}

/// Where the "Playing from" caption leads, in both layouts (NowPlayingScreen.kt's
/// `openPlaybackOrigin`): the party for a track someone else queued, the queue itself for a
/// queue-built session, otherwise back to the album or playlist the session started from.
@MainActor
enum PlayerPlaybackOrigin {
    static func open(song: Song, player: PlayerController, router: AppRouter, model: NowPlayingModel) {
        Haptics.shared.play(.tap)
        if case .playedBy = player.playingFrom {
            router.nowPlaying.close()
            router.open(.listenTogether)
        } else if song.playbackSourceType == .queue {
            withAnimation(NowPlayingMotion.collapse) { model.panes.openQueue() }
        } else if let source = player.playingFromSource {
            router.openPlaybackSource(source)
        }
    }
}

// MARK: - Credits

/// Title and artist, the heart, and the menu. The title opens the album and the artist the artist,
/// when YouTube gave ids for them. Liking is about this song, so it sits by the credits; guests
/// get nothing to tap, and neither does a local file, which has no YouTube identity to rate.
struct PlayerCredits: View {
    let song: Song
    let model: NowPlayingModel
    /// The collapsed header over the lyrics or the queue: smaller, and it doesn't crawl.
    var compact = false
    /// Landscape: one static line, tail-truncated like Apple Music. The marquee draws two
    /// copies of a long title; in the narrow right column both copies are visible at once
    /// mid-scroll and read as two overlapping titles, so landscape never marquees.
    var staticTitle = false
    /// Temporarily pauses marquee re-measurement & scrolling during Cover ↔ Lyrics transitions so
    /// the title and artist glide continuously without flickering or dropping frames.
    var pauseMarquee = false

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    @State private var titleOverflowing = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: compact ? 0 : 1) {
                HStack(spacing: 6) {
                    if staticTitle {
                        Text(song.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("nowPlaying.title")
                    } else {
                        PlayerMarqueeText(text: song.title, font: compact ? .headline : .title3.weight(.bold), enabled: !compact && !pauseMarquee,
                                    onOverflowChange: { titleOverflowing = $0 })
                            .accessibilityIdentifier("nowPlaying.title")
                    }
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { open(song.albumId) }
                .accessibilityAddTraits(song.albumId == nil ? [] : .isLink)
                Group {
                    if staticTitle {
                        Text(song.artist)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        PlayerMarqueeText(text: song.artist, font: compact ? .subheadline.weight(.medium) : .title3.weight(.medium),
                                    color: .white.opacity(0.55), enabled: !compact && !pauseMarquee,
                                    startDelay: titleOverflowing ? PlayerMarqueeText.artistStagger : 0)
                    }
                }
                    .contentShape(Rectangle())
                    .onTapGesture { openArtist(song.artistId, name: song.artist) }
                    .accessibilityAddTraits(song.artistId == nil ? [] : .isLink)
                    .accessibilityIdentifier("nowPlaying.artist")
            }
            .padding(.trailing, staticTitle ? 12 : 0)
            .clipped()
            // Update track title & artist crisply without cross-dissolve so old & new titles never
            // ghost/overlap on top of each other during track skips (preserving marquee scroll).
            .contentTransition(.identity)
            .animation(nil, value: "\(song.title)\u{1F}\(song.artist)")
            if app.accounts.isSignedIn && song.localUri == nil {
                let liked = player.likeStatus(of: song) == .like
                Button {
                    Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                    player.toggleLike(song)
                } label: {
                    PlayerCircleGlyph(symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart, active: liked)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(liked ? L10n.removeFromLiked : L10n.like)
                .accessibilityIdentifier("nowPlaying.like")
            }
            PlayerMenuButton(model: model)
        }
        .frame(height: compact ? NowPlayingLayout.thumbSize : NowPlayingLayout.headerHeight)
    }

    private func open(_ browseId: String?) {
        guard let browseId, !browseId.isEmpty else { return }
        Haptics.shared.play(.tap)
        router.nowPlaying.close()
        router.open(AppRoute.browse(browseId))
    }

    private func openArtist(_ browseId: String?, name: String) {
        guard let browseId, !browseId.isEmpty else { return }
        Haptics.shared.play(.tap)
        router.nowPlaying.close()
        let seed = BrowseItem(browseId: browseId, title: name, subtitle: L10n.artist, thumbnailUrl: nil, type: .artist)
        router.open(.artist(browseId: browseId, seed: seed))
    }
}

// MARK: - Menu

/// What the disc beside the credits is, and what pressing it does (Android's `CircleGlyph` in
/// NowPlayingScreen.kt, commit 89912638).
///
/// While the lyrics are up the menu glyph becomes the share entry: the same pick mode a long press
/// on a line opens, only on a player whose panel actually has lines to pick. While picking it
/// becomes the way back out — the bar below already holds Share. The revert cue keeps the glyph it
/// always had, because it is about the recording that is playing rather than about the page.
struct PlayerMenuEntry: Equatable {
    enum Action: Equatable {
        /// The song's menu, the disc's usual job.
        case menu
        /// Enter the pick mode with nothing chosen: the header names no line.
        case startPick
        /// Leave the pick mode.
        case cancelPick
    }

    var action: Action
    /// What the disc draws.
    var symbol: String
    /// What VoiceOver reads, and what the glyph means.
    var label: String
    /// The press that goes with it. Android gives the share glyph `Select` and the menu `Tap`.
    var haptic: Haptic

    static func entry(showsRevertCue: Bool, lyricsShareVisible: Bool, picking: Bool) -> PlayerMenuEntry {
        if showsRevertCue {
            return PlayerMenuEntry(action: .menu, symbol: "arrow.uturn.backward", label: L10n.more, haptic: .tap)
        }
        guard lyricsShareVisible else {
            return PlayerMenuEntry(action: .menu, symbol: AppSymbol.more, label: L10n.more, haptic: .tap)
        }
        if picking {
            return PlayerMenuEntry(action: .cancelPick, symbol: "xmark", label: L10n.cancel, haptic: .select)
        }
        return PlayerMenuEntry(action: .startPick, symbol: AppSymbol.share, label: L10n.share, haptic: .select)
    }
}

/// The disc beside the credits: opens the song's menu with the player's own rows in it (which
/// recording is playing, the sleep timer, the lyrics offset), as MainActivity's `onOpenMenu` does
/// with `menuFromPlayer` — and, while the lyrics are up, the way into and out of the pick mode.
struct PlayerMenuButton: View {
    let model: NowPlayingModel
    @Environment(LyricsShareController.self) private var share: LyricsShareController?

    /// Android's `lyricsShareGlyphVisible`: the page has to be the lyrics, there has to be a card
    /// to make here, and the panel has to hold something to pick.
    private var lyricsShareVisible: Bool {
        guard share != nil else { return false }
        return model.panes.lyricsOpen && !(model.lyrics.lines?.isEmpty ?? true)
    }

    private var entry: PlayerMenuEntry {
        PlayerMenuEntry.entry(showsRevertCue: model.showsRevertCue,
                              lyricsShareVisible: lyricsShareVisible,
                              picking: share?.picking ?? false)
    }

    var body: some View {
        let entry = self.entry
        Button {
            Haptics.shared.play(entry.haptic)
            switch entry.action {
            case .menu: model.sheet = .songActions
            case .startPick: share?.beginPicking()
            case .cancelPick: share?.cancel()
            }
        } label: {
            PlayerCircleGlyph(symbol: entry.symbol)
        }
        .buttonStyle(.plain)
        // The identifier stays the same handle for the disc wherever it leads; the label is what
        // says which of the three it is.
        .accessibilityLabel(entry.label)
        .accessibilityIdentifier("nowPlaying.more")
    }
}

// MARK: - Deck

/// The controls pinned to the foot of the player: the scrubber, the transport, the volume, and the
/// lyrics / output / queue row with the output name under it. Measured at its natural height, so
/// the controls sit in the same place on every screen and the artwork gets what's left.
struct PlayerDeck: View {
    let song: Song
    let model: NowPlayingModel
    /// Spare height a tall screen spends around the transport rather than as a hole.
    var spread: CGFloat = 0
    var showsActions = true
    var compact = false
    /// Landscape: flexible gaps so the deck fills its column — scrubber, transport and volume
    /// distribute evenly down the right side and the volume row is pinned to the foot, level
    /// with the left column's action row, instead of the whole deck huddling at the top.
    var distributed = false
    /// Optional fixed horizontal spacing between the transport buttons when centred (landscape).
    /// Leaving this `nil` preserves portrait's evenly distributed transport row.
    var transportSpacing: CGFloat? = nil

    @Environment(AppSettings.self) private var settings

    /// Fixed vertical height occupied by `PlayerLyricStrip` (26 pt height + 2 pt bottom padding)
    /// when shown in Cover mode, used to keep `deckBase` and `spread` invariant across Cover ↔ Lyrics.
    static let lyricStripFootprint: CGFloat = 28

    /// Shared equal vertical spacing for the three portrait control bands:
    /// Credits ↔ (Lyric strip + Scrubber) ↔ Transport ↔ Volume.
    static func portraitBandGap(spread: CGFloat) -> CGFloat {
        16 + spread * 0.36
    }

    var body: some View {
        let lyricsOpen = model.panes.lyricsOpen
        let lyricStripLocked = lyricsOpen || model.isLyricsTapLocked
        VStack(spacing: 0) {
            // Keep the 28 pt lyric-strip slot permanently mounted in the VStack so toggling
            // Cover ↔ Lyrics never inserts/removes layout height or jitters the artwork geometry.
            // Also block hit-testing during downward dismiss drags & 0.25 s cooldown so releasing
            // a downward swipe never misfires into Lyrics Mode.
            PlayerLyricStrip(session: model.lyrics, active: !lyricsOpen) {
                guard !model.isLyricsTapLocked else { return }
                model.openLyrics(fromStrip: true)
            }
            .frame(height: Self.lyricStripFootprint, alignment: .top)
            .clipped()
            .offset(y: lyricsOpen && model.lyricsOpenedFromStrip ? -10 : 0)
            .opacity(lyricsOpen ? 0 : 1)
            .animation(
                lyricsOpen ? NowPlayingMotion.fastOut : NowPlayingMotion.stagedIn,
                value: lyricsOpen
            )
            .allowsHitTesting(!lyricStripLocked)
            .accessibilityHidden(lyricsOpen)
            PlayerQualityScrubberHost(scrub: model.scrub)
            // Equal vertical rhythm across credits, lyric+scrubber, transport, and volume in portrait,
            // while keeping compact landscape controls cleanly separated with zero overlap.
            if distributed {
                Spacer(minLength: compact ? 6 : 14)
            } else {
                Spacer().frame(height: compact ? 6 : Self.portraitBandGap(spread: spread))
            }
            PlayerTransport(compact: compact, buttonSpacing: transportSpacing)
            if distributed {
                Spacer(minLength: compact ? 6 : 14)
            } else {
                Spacer().frame(height: compact ? 8 : Self.portraitBandGap(spread: spread))
            }
            if settings.hideVolumeBar {
                // The slot keeps its footprint: a display preference shouldn't move the controls.
                Color.clear.frame(height: 32)
            } else {
                PlayerVolumeRow { model.volumeDragging = $0 }
            }
            if showsActions {
                Spacer().frame(height: 12 + spread * 0.28)
                PlayerActions(song: song, model: model)
            }
        }
    }
}

/// Isolates high-frequency lossless upgrade & stream-quality observations (`qualityUpgrade`,
/// `isSwappingCurrent`, `NerdStats.shared.racingLossless`, `stats`, `currentStream`) inside the
/// scrubber band so status transitions never redraw the rest of `PlayerDeck`.
private struct PlayerQualityScrubberHost: View {
    let scrub: PlayerScrub

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings

    var body: some View {
        PlayerScrubberView(
            scrub: scrub,
            loading: player.isSwappingVersion,
            badge: PlayerQuality.badge(player: player, app: app),
            technicalSpecs: PlayerNerdStatsText.compactBadgeSpec(PlayerQuality.snapshot(player: player)),
            showsTechnicalSpecsOnTap: settings.showNerdStats
        )
    }
}

/// The transport, reading the playhead in a scope of its own: back is lit once the track is far
/// enough in to restart, and that check ticks with the position.
struct PlayerTransport: View {
    var compact = false
    var buttonSpacing: CGFloat? = nil

    @Environment(PlayerController.self) private var player

    var body: some View {
        let locked = player.controlsLocked
        PlayerTransportRow(
            isPlaying: player.playWhenReady,
            isLoading: player.pipelineStatus == .resolving || player.isSwappingVersion,
            previousEnabled: PlayerTransportState.previousEnabled(controlsLocked: locked, hasPrevious: player.hasPrevious, position: player.position),
            nextEnabled: PlayerTransportState.nextEnabled(controlsLocked: locked, hasNext: player.hasNext),
            compact: compact,
            buttonSpacing: buttonSpacing,
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        )
    }
}

/// The lyrics / output / queue row and the output name under it.
struct PlayerActions: View {
    let song: Song
    let model: NowPlayingModel
    /// The output name under the row. Landscape leaves it off: there the row itself lines up
    /// with the volume slider opposite, and a caption under one side only broke that line
    /// (and, unlocalised, it read as a raw key — "personal_phone").
    var showsOutputCaption = true

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(spacing: 12) {
            PlayerActionRow(
                panes: model.panes,
                shuffleEnabled: player.shuffleEnabled,
                repeatMode: player.repeatMode,
                autoplayEnabled: player.isAutoplayEnabled,
                party: model.party,
                onToggleLyrics: { model.toggleLyrics() },
                onToggleQueue: { model.toggleQueue() },
                onToggleShuffle: { player.toggleShuffle() },
                onCycleRepeat: { player.cycleRepeatMode() },
                onToggleAutoplay: { player.toggleAutoplay() },
                onOpenOutput: { model.sheet = .output },
                onParty: openListenTogether
            )
            // In a party the caption is the jam's name, which this view can't reword; if that
            // came back as a raw localisation key, leave the caption off rather than show it.
            if showsOutputCaption, !(model.party.inParty && model.party.jamName.contains("_")) {
                PlayerOutputCaptionHost(
                    party: model.party,
                    onOpenOutput: { model.sheet = .output },
                    onOpenParty: openListenTogether
                )
            }
        }
    }

    private func openListenTogether() {
        router.nowPlaying.close()
        router.open(.listenTogether)
    }
}

/// Isolates `AudioOutputStatus.shared.current` and `PlayerQuality.snapshot(player:)` reads from
/// `PlayerActions.body` so multi-step pipeline updates during lossless swaps redraw only this
/// single caption line.
private struct PlayerOutputCaptionHost: View {
    let party: PlayerPartyBadge
    let onOpenOutput: () -> Void
    let onOpenParty: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app

    var body: some View {
        let output = AudioOutputStatus.shared.current
        let accountName = app.accounts.activeProfile?.name
        PlayerOutputCaption(
            outputName: Self.displayName(PlayerOutputLabel.activeName(of: output.outputs, accountName: accountName)),
            party: party,
            shines: PlaybackQualityBadge.outputCaptionShines(
                stats: PlayerQuality.snapshot(player: player),
                output: output,
                inParty: party.inParty
            ),
            action: { if party.inParty { onOpenParty() } else { onOpenOutput() } }
        )
    }

    /// A missing translation surfaces as its raw key ("personal_phone", "this_phone", …).
    /// Swap the known keys for plain, language-neutral names so the caption never shows one;
    /// a properly localised string, or a device's own name, passes through untouched.
    private static func displayName(_ name: String) -> String {
        switch name {
        case "personal_phone", "this_phone": return "iPhone"
        case "wired_headphones": return "Headphones"
        case "usb_audio": return "USB"
        case "hdmi_output": return "HDMI"
        default: return name
        }
    }
}

// MARK: - Quality

@MainActor
enum PlayerQuality {
    static func snapshot(player: PlayerController) -> NerdStats.Snapshot? {
        PlayerNerdStatsText.snapshot(
            stats: player.stats,
            stream: player.currentStream,
            itemID: playingItemID(player),
            sourceOnDisk: player.sourceOnDisk
        )
    }

    /// The id the engine plays the current row under, rendition tag included: a quality upgrade
    /// reopens the row as `<id>#<tag>`, and the stats measured on that copy are the ones to show.
    static func playingItemID(_ player: PlayerController) -> String? {
        player.currentSong.map(player.sources.engineItemID(for:))
    }

    /// Whether any configured source above YouTube is currently enabled under the playback ceiling.
    static func hasUpgradeSources(app: AppModel) -> Bool {
        // Read the observable config list so SwiftUI updates when sources are toggled or reordered.
        _ = app.sourceRegistry.configs
        return app.sourceResolver.canSubstituteForYouTube(app.qualityCeiling.currentRequest)
    }

    /// Whether at least one lossless-capable source above YouTube is enabled, regardless of the
    /// current network's quality ceiling (so single-track lossless upgrade is offered on Cellular).
    static func hasLosslessUpgradeSources(app: AppModel) -> Bool {
        _ = app.sourceRegistry.configs
        return app.sourceResolver.canSubstituteForYouTube(.playback(.lossless, directSource: .off))
    }

    /// Whether the currently playing track is already decoded or streaming as Lossless / Hi-Res / Atmos.
    static func isCurrentlyLossless(player: PlayerController) -> Bool {
        if let stream = player.currentStream {
            if stream.format.isLossless == true { return true }
            if stream.format.isDolbyAtmos { return true }
        }
        if let stats = snapshot(player: player) {
            if stats.isLossless || stats.isDolbyAtmos { return true }
        }
        return false
    }

    /// Whether an initial load of the current track can still be substituted or upgraded by a
    /// higher-ranked source.
    static func canUpgrade(player: PlayerController, app: AppModel) -> Bool {
        guard let song = player.currentSong,
              !song.isVideo,
              song.localUri == nil,
              PlaybackSourceFactory.localFileURL(of: song) == nil,
              player.sources.savedFile(song) == nil,
              player.sources.networkSource(song) == nil,
              SourceRegistry.parseTrackKey(song.videoId) == nil,
              !OriginalVersion.shared.isPinned(song.videoId),
              !player.sources.streamChoice.substitutesRefused(for: song.videoId) else {
            return false
        }
        return hasUpgradeSources(app: app)
    }

    /// The badge between the timestamps, decided by PlaybackPolicy on measured figures.
    static func badge(player: PlayerController, app: AppModel) -> PlaybackQualityBadge? {
        // While a quality upgrade or version swap is actively running, display a single clean
        // "Switching quality…" label so it never overlaps with "Lossless" / "Hi-Res".
        if player.engine.isSwappingCurrent || player.isSwappingVersion || player.qualityUpgrade?.isUpgrading == true {
            return .upgrading(alreadyHighQuality: false)
        }
        // A copy opening off the disk isn't waiting on a better one: before it is measured, its
        // load read as "Upgrading quality" over an Atmos copy already kept whole.
        let onDisk = player.currentSong.map { player.sources.playingFromCache(for: $0.videoId) } ?? false
        let singleTrackLossless = player.currentSong != nil
            && app.qualityUpgrades.singleTrackLosslessOverrideID == player.currentSong?.videoId
        let isUpgradingQuality = NerdStats.shared.isRacing(player.currentSong?.videoId)
        return PlaybackQualityBadge.resolve(
            isLoading: player.isBuffering && !onDisk,
            stillRacing: isUpgradingQuality,
            effectiveQuality: singleTrackLossless ? .lossless : app.qualityCeiling.effectiveQuality,
            stats: snapshot(player: player),
            canUpgrade: singleTrackLossless || canUpgrade(player: player, app: app)
        )
    }
}

enum NowPlayingMotion {
    /// Unified critically-damped spring shared by the persistent artwork view, deck reveal, and panes.
    static let collapseDuration = 0.36
    static let collapse = Animation.spring(response: 0.36, dampingFraction: 0.90)
    /// Coordinated spring when tapping the single-line lyric strip into full lyrics.
    static let lyricZoom = Animation.spring(response: 0.36, dampingFraction: 0.90)
    /// Graceful spring for mid-playback 16:9 MV -> 1:1 official album artwork morphing.
    static let aspectMorph = Animation.spring(response: 0.42, dampingFraction: 0.86)
    /// Fast exit / delayed entrance opacity transitions preventing double-title and overlay ghosting.
    static let fastOut = Animation.easeOut(duration: 0.085)
    static let stagedIn = Animation.easeOut(duration: 0.20).delay(0.10)
}
