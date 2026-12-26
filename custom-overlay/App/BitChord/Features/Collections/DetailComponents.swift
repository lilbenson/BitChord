import BitChordCore
import Canvas
import Observation
import SwiftUI
import Theming
import UIKit
import UIKit.UIGestureRecognizerSubclass

// The pieces of ui/screens/DetailScreen.kt both page kinds share: the artwork backdrop and the
// glass across its foot, the circular action buttons and the white Play pill, the About block,
// section headings, and the three kinds of track row (full, compact, suggested).

extension ArtworkPalette {
    var backgroundColor: Color { background.color }
    var washColor: Color { wash.color }
    var accentColor: Color { accent.color }
    var onBackgroundColor: Color { onBackground.color }
    var onBackgroundVariantColor: Color { onBackgroundVariant.color }
    var dividerColor: Color { divider.color }
    var elevatedColor: Color { elevated.color }
}

/// How far past the foot of the artwork the title block hangs, so it sits on the blurred colour
/// rather than on whatever the bottom of the sleeve is busy with (DetailScreen.kt's HEADER_DROP).
let detailHeaderDrop: CGFloat = 44

/// The artwork's height: the page's width over the ratio, capped at 60% of the page so a wide
/// window doesn't get a hero taller than itself.
func detailArtHeight(size: CGSize, isArtist: Bool) -> CGFloat {
    let ratio: CGFloat = isArtist ? 0.95 : 0.92
    return min(size.width / ratio, size.height * 0.6)
}

/// The track list's bottom inset, so the last rows scroll clear of the tab bar and the mini
/// player (MainActivity's `listPadding.bottom`: 210 dp with something playing, 140 dp without).
/// The scroll view's own safe-area inset already covers what the system reports it covers; the
/// rest of Android's inset is added on top of it.
func detailBottomInset(bottomInset: CGFloat, isPlaying: Bool) -> CGFloat {
    max(0, (isPlaying ? 210 : 140) - bottomInset)
}

/// `detailBottomInset` for a page that isn't laid out in a GeometryReader of its own (the Library,
/// Show all, History, an artist): MainActivity hands every one of them the same `listPadding`, so
/// their last card or row scrolls clear of the mini player and the tab bar too. Reads the scroll
/// view's reported bottom inset and adds the rest of Android's as a content margin.
struct CollectionsListBottomInset: ViewModifier {
    @Environment(PlayerController.self) private var player
    @State private var reported: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .softBottomScrollEdge()
            .trackBottomChromeScroll()
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { reported = $0 }
            .contentMargins(.bottom, detailBottomInset(bottomInset: reported, isPlaying: player.hasCurrentSong),
                            for: .scrollContent)
    }
}

extension View {
    func collectionsListBottomInset() -> some View { modifier(CollectionsListBottomInset()) }
}

/// The page wash (ArtworkBackdrop.kt's ArtworkWash): the wash colour down to where the artwork
/// stops, easing into the page background below, with two faint lobes of the accent and the
/// elevated colour just under the sleeve.
struct ArtworkWash: View {
    let palette: ArtworkPalette
    var washFraction: CGFloat = 0.62

    var body: some View {
        GeometryReader { proxy in
            let wash = palette.wash
            let background = palette.background
            ZStack {
                LinearGradient(stops: [
                    .init(color: wash.color, location: 0),
                    .init(color: wash.color, location: washFraction),
                    .init(color: wash.mixed(with: background, fraction: 0.12).color, location: washFraction + (1 - washFraction) * 0.35),
                    .init(color: wash.mixed(with: background, fraction: 0.55).color, location: washFraction + (1 - washFraction) * 0.70),
                    .init(color: background.color, location: 1),
                ], startPoint: .top, endPoint: .bottom)
                // Centred in place rather than offset, so no lobe is cut off by its own frame.
                RadialGradient(colors: [palette.accent.withAlpha(0.13).color, .clear],
                               center: UnitPoint(x: 0.12, y: washFraction + 0.08), startRadius: 0,
                               endRadius: proxy.size.width * 0.8)
                RadialGradient(colors: [palette.elevated.withAlpha(0.30).color, .clear],
                               center: UnitPoint(x: 0.96, y: washFraction + 0.30), startRadius: 0,
                               endRadius: proxy.size.width * 0.95)
            }
            .drawingGroup()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The artwork across the top of the page, settled onto the wash at its foot, with one pane of
/// glass laid across the join (DetailScreen.kt's PageBackground + MergeBand). The blur samples both
/// sides of the join so the sleeve and the page read as one surface; with "Reduce dynamic blur" on,
/// only the gradient settles the foot, as on Android.
struct DetailArtworkHeaderBackground: View {
    let artwork: String?
    let palette: ArtworkPalette
    let artHeight: CGFloat
    let reduceBlur: Bool
    /// An album's looping clip: above the still art, below the gradient that settles it onto the
    /// page. Always running — there is no transport here to follow, and the page is only up while
    /// it is being read.
    var canvas: CanvasArtwork?
    var customImage: UIImage? = nil
    /// Editorial poster cover used when opening a playlist from the Home seasonal/festival shelf.
    var seasonalPoster: SeasonalPosterDescriptor? = nil
    /// True on Album detail pages so genuinely rectangular official album covers can float cleanly
    /// uncropped over a blurred cover backdrop instead of getting cropped to square.
    var isAlbum: Bool = false
    /// Safe-area top inset so stretchy pull-down measures displacement from the physical top edge
    /// (`minY + topInset > 0`) and sizes the top legibility scrim above status bar / nav buttons.
    var topInset: CGFloat = 0

    @State private var albumCoverImage: UIImage?

    var body: some View {
        GeometryReader { headerGeo in
            let minY = headerGeo.frame(in: .named("detail")).minY
            // When the ScrollView ignores the top safe area inside `.named("detail")`, resting
            // `minY` sits at `-topInset`; pulling down pushes `minY + topInset` above 0.
            let pull = max(minY + topInset, 0)
            let stretchedHeight = artHeight + pull
            let scrimHeight = max(topInset + 64, 112)

            ZStack(alignment: .top) {
                art(width: headerGeo.size.width, height: stretchedHeight)
                    .overlay {
                        if let canvas {
                            PlayerCanvasView(canvas: canvas, isPlaying: true)
                                .frame(width: headerGeo.size.width, height: stretchedHeight)
                                .clipped()
                                .accessibilityIdentifier("detail.canvas")
                        }
                    }
                    // Top legibility scrim so status bar time/battery and back/sort buttons stay
                    // crisp over bright covers both at rest and while pulling down.
                    .overlay(alignment: .top) {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.46), location: 0),
                            .init(color: .black.opacity(0.22), location: 0.55),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                        .frame(height: scrimHeight)
                        .allowsHitTesting(false)
                    }
                    // Bottom dissolve into the page wash.
                    .overlay {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.55),
                            .init(color: palette.wash.withAlpha(0.88).color, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .frame(width: headerGeo.size.width, height: stretchedHeight)
                    .clipped()
                    .offset(y: -pull)

                if !reduceBlur {
                    // The merge band: centred on the artwork's foot, arriving from nothing and leaving
                    // to nothing so it has no edge of its own. Rasterised via `.drawingGroup()` so GPU
                    // caches the blurred texture across scrolling and device rotation.
                    art(width: headerGeo.size.width, height: artHeight)
                        .blur(radius: 40, opaque: true)
                        .overlay(palette.wash.withAlpha(0.35).color)
                        .frame(width: headerGeo.size.width, height: 220, alignment: .bottom)
                        .clipped()
                        .mask(LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.5),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom))
                        .drawingGroup()
                        .offset(y: artHeight - 110)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: headerGeo.size.width, height: artHeight + detailHeaderDrop, alignment: .top)
        }
        .frame(height: artHeight + detailHeaderDrop, alignment: .top)
        .accessibilityHidden(true)
        .task(id: isAlbum ? artwork : nil) {
            guard isAlbum, let raw = artwork,
                  let resolved = Artwork.uncropped(raw, maxPixels: ArtworkSize.header),
                  let url = URL(string: resolved) else {
                albumCoverImage = nil
                return
            }
            albumCoverImage = await ArtworkImageCache.shared.image(for: url, pixels: ArtworkSize.header)
        }
    }

    @ViewBuilder
    private func art(width: CGFloat, height: CGFloat) -> some View {
        if let customImage {
            Image(uiImage: customImage)
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .clipped()
                .background(palette.elevatedColor)
        } else if let seasonalPoster {
            SeasonalEditorialPosterView(descriptor: seasonalPoster, cornerRadius: 0, isHeader: true)
                .frame(width: width, height: height)
                .clipped()
        } else if isAlbum, let img = albumCoverImage,
                  Artwork.isRectangularCover(width: Double(img.size.width), height: Double(img.size.height)) {
            // Preserve genuinely rectangular official album covers completely uncropped over a
            // matching soft-blurred backdrop so cover typography and framing are never cut off.
            let cardMaxW = max(width - 48, 120)
            let cardMaxH = max(height - topInset - 92, 120)
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            ZStack {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .blur(radius: 34)
                    .overlay(Color.black.opacity(0.28))
                    .clipped()
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: cardMaxW, maxHeight: cardMaxH)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                    .shadow(color: .black.opacity(0.38), radius: 18, y: 8)
                    .padding(.top, max(topInset * 0.5, 12))
                    .padding(.bottom, 58)
            }
            .frame(width: width, height: height)
            .clipped()
            .background(palette.elevatedColor)
        } else {
            ArtworkImage(artwork, pixels: ArtworkSize.header, cornerRadius: 0)
                .frame(width: width, height: height)
                .clipped()
                .background(palette.elevatedColor)
        }
    }
}

/// A small circular icon button over glass (DetailScreen.kt's CircleIconButton): Shuffle, Search,
/// More, and the save / subscribe toggle.
struct CircleIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 50
    var haptic: Haptic = .tap
    var highlighted = false
    var identifier: String?
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(haptic)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(highlighted ? Color.white : Color.primary)
                .frame(width: size, height: size)
                .background {
                    if highlighted {
                        Circle()
                            .fill(Color.accentColor)
                            .shadow(color: Color.accentColor.opacity(0.38), radius: 6, y: 2)
                    } else {
                        Circle()
                            .fill(.ultraThinMaterial)
                    }
                }
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(highlighted ? 0.28 : 0.10), lineWidth: highlighted ? 0.75 : 0.5)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityIdentifier(identifier ?? "")
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

/// The Play/Pause control (DetailScreen.kt's PlayPill): a fixed white surface with black content so
/// the primary action survives every palette. Releases use the icon-only circle; the artist keeps
/// the labelled pill.
struct PlayPill: View {
    var iconOnly = false
    var size: CGFloat = 50
    var isPlaying = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(isPlaying ? .pause : .resume)
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isPlaying ? AppSymbol.pause : AppSymbol.play)
                    .font(.system(size: iconOnly ? size * 0.4 : 17, weight: .bold))
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                if !iconOnly {
                    Text(isPlaying ? L10n.pause : L10n.play).font(CollectionsType.title)
                }
            }
            .foregroundStyle(.black)
            .frame(width: iconOnly ? size : nil, height: size)
            .padding(.horizontal, iconOnly ? 0 : 32)
            .background(Color.white, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
        .accessibilityLabel(isPlaying ? L10n.pause : L10n.play)
        .accessibilityIdentifier("detail.play")
    }
}

/// Isolated Play/Pause circular white button for album & playlist headers (portrait and landscape).
/// Observes `player.currentSong` and `player.playWhenReady` locally so playback changes never
/// invalidate the parent `AlbumPlaylistScreen` or its 500+ song track list.
struct PlaylistPlayPauseButton: View {
    let browseId: String
    let pageTitle: String
    var size: CGFloat = 50
    let onPlayFromStart: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        let isThisCollection = Self.isPlayingCollection(player.currentSong, browseId: browseId, pageTitle: pageTitle)
        let isPlayingThis = isThisCollection && player.playWhenReady

        PlayPill(iconOnly: true, size: size, isPlaying: isPlayingThis) {
            if isThisCollection {
                if player.playWhenReady {
                    player.pause()
                } else {
                    player.play()
                }
            } else {
                onPlayFromStart()
            }
        }
    }

    static func isPlayingCollection(_ song: Song?, browseId: String, pageTitle: String) -> Bool {
        guard let song else { return false }
        if let sourceId = song.playbackSourceId, !sourceId.isEmpty {
            return sourceId == browseId
        }
        if !pageTitle.isEmpty, let sourceTitle = song.playbackSource, sourceTitle == pageTitle {
            return true
        }
        return false
    }
}

/// Isolated Shuffle circular toggle button for album, playlist, and artist headers.
/// Observes `player.shuffleEnabled` and `player.currentSong` locally so shuffle toggles never
/// redraw the parent collection screen or its track rows.
struct PlaylistShuffleButton: View {
    let browseId: String
    let pageTitle: String
    var size: CGFloat = 50
    let onShufflePlay: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        let shuffleOn = player.shuffleEnabled
        let isThisCollection = PlaylistPlayPauseButton.isPlayingCollection(
            player.currentSong,
            browseId: browseId,
            pageTitle: pageTitle
        )
        CircleIconButton(
            symbol: AppSymbol.shuffle,
            label: shuffleOn ? L10n.shuffleOn : L10n.shuffleOff,
            size: size,
            haptic: shuffleOn ? .toggleOff : (isThisCollection ? .toggleOn : .resume),
            highlighted: shuffleOn,
            identifier: "detail.shuffle"
        ) {
            if shuffleOn {
                player.toggleShuffle()
            } else if isThisCollection {
                player.toggleShuffle()
            } else {
                onShufflePlay()
            }
        }
    }
}

/// A section heading on a page, in the page's colours (DetailScreen.kt's SectionHeading).
struct DetailSectionHeading: View {
    let title: String
    let palette: ArtworkPalette
    var onShowAll: (() -> Void)?

    var body: some View {
        HStack {
            Text(title)
                .font(CollectionsType.headline)
                .foregroundStyle(palette.onBackgroundColor)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let onShowAll {
                Button(L10n.showAll, action: onShowAll)
                    .font(CollectionsType.titleSmall)
                    .foregroundStyle(palette.accentColor)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("showAll")
            }
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

/// YouTube's editorial note, collapsed to three lines with a tap to read the rest
/// (DetailScreen.kt's AboutSection). "More" only appears once the collapsed text is measured to
/// have lost something, so a two-line bio has no toggle with nothing behind it.
struct AboutSection: View {
    let title: String
    let text: String
    let palette: ArtworkPalette

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var clippedHeight: CGFloat = 0

    private var clipped: Bool { fullHeight > clippedHeight + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(CollectionsType.title)
                .foregroundStyle(palette.onBackgroundColor)
                .padding(.top, 2)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(CollectionsType.body.weight(.medium))
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(expanded ? nil : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) { measurements }
                .contentShape(Rectangle())
                .onTapGesture { if clipped || expanded { toggle() } }
            if clipped || expanded {
                Button(expanded ? L10n.less : L10n.more, action: toggle)
                    .font(CollectionsType.label)
                    .foregroundStyle(palette.accentColor)
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, CollectionsMetrics.aboutGutter)
        .accessibilityIdentifier("detail.about")
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
    }

    /// The text laid out twice, invisibly — whole and at three lines — to learn whether the
    /// collapsed copy hides anything.
    private var measurements: some View {
        ZStack(alignment: .topLeading) {
            Text(text).font(CollectionsType.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { Color.clear.preference(key: FullHeightKey.self, value: $0.size.height) })
            Text(text).font(CollectionsType.body.weight(.medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { Color.clear.preference(key: ClippedHeightKey.self, value: $0.size.height) })
        }
        .hidden()
        .onPreferenceChange(FullHeightKey.self) { fullHeight = $0 }
        .onPreferenceChange(ClippedHeightKey.self) { clippedHeight = $0 }
        .accessibilityHidden(true)
    }

    private struct FullHeightKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private struct ClippedHeightKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

/// One track on a page or list (Common.kt's SongRow): the artwork or, on an album, the sleeve's own
/// track number; the title (accent while it's the current track); artist and download format; the
/// downloaded tick; the now-playing glyph; the duration; and the ⋮ menu. Tap plays, hold or ⋮ opens
/// the song menu, a sideways swipe queues it.
struct CollectionsSongRow: View {
    let song: Song
    var trackNumber: Int?
    var subtitleColor: Color = .secondary
    var titleColor: Color = .primary
    /// Nil leaves downloaded rows unmarked (a page that is itself a reading of this device).
    var downloadedTint: Color? = .accentColor
    var activeTint: Color = .accentColor
    var swipeToQueue = true
    var trailingPadding: CGFloat = CollectionsMetrics.gutter
    let onTap: () -> Void
    let onMore: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        // Subscribe ONLY to this song's isolated per-track state so track switches / quality
        // upgrades update at most 2 rows instead of redrawing the entire 500+ song playlist.
        let rowState = player.rowPlaybackState(for: song)
        CollectionsSongRowBody(
            song: song,
            trackNumber: trackNumber,
            subtitleColor: subtitleColor,
            titleColor: titleColor,
            downloadedTint: downloadedTint,
            activeTint: activeTint,
            swipeToQueue: swipeToQueue,
            trailingPadding: trailingPadding,
            isCurrent: rowState.isCurrent,
            isPlaying: rowState.isPlaying,
            onTap: onTap,
            onMore: onMore,
            onPlayNext: { player.playNext([song]) },
            onAddToQueue: { player.addToQueue([song]) }
        )
        .equatable()
    }
}

/// Equatable inner row so SwiftUI skips diffing/re-layout whenever a row's own props are unchanged.
private struct CollectionsSongRowBody: View, Equatable {
    let song: Song
    let trackNumber: Int?
    let subtitleColor: Color
    let titleColor: Color
    let downloadedTint: Color?
    let activeTint: Color
    let swipeToQueue: Bool
    let trailingPadding: CGFloat
    let isCurrent: Bool
    let isPlaying: Bool
    let onTap: () -> Void
    let onMore: () -> Void
    let onPlayNext: () -> Void
    let onAddToQueue: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.song == rhs.song
            && lhs.trackNumber == rhs.trackNumber
            && lhs.isCurrent == rhs.isCurrent
            && lhs.isPlaying == rhs.isPlaying
            && lhs.trailingPadding == rhs.trailingPadding
            && lhs.swipeToQueue == rhs.swipeToQueue
            && lhs.subtitleColor == rhs.subtitleColor
            && lhs.titleColor == rhs.titleColor
            && lhs.downloadedTint == rhs.downloadedTint
            && lhs.activeTint == rhs.activeTint
    }

    var body: some View {
        HStack(spacing: 0) {
            leading(isCurrent: isCurrent, isPlaying: isPlaying)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: isCurrent ? activeTint : titleColor)
                Text([song.artist.isEmpty ? nil : song.artist, song.downloadFormat].compactMap { $0 }.joined(separator: " · "))
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let downloadedTint {
                DownloadedBadge(videoId: song.videoId, tint: downloadedTint)
            }
            if isCurrent && trackNumber == nil {
                nowPlayingGlyph(isPlaying: isPlaying, size: 20)
                    .padding(.leading, 8)
            }
            if let duration = song.durationText, !duration.isEmpty {
                Text(duration)
                    .font(CollectionsType.label.weight(.medium).monospacedDigit())
                    .foregroundStyle(subtitleColor)
                    .padding(.leading, 8)
            }
            Button {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, minHeight: 36)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.leading, CollectionsMetrics.gutter)
        .padding(.trailing, trailingPadding)
        .padding(.vertical, 4)
        .background(isCurrent ? activeTint.opacity(0.14) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMore()
        }
        .modifier(SwipeToQueue(enabled: swipeToQueue, onPlayNext: onPlayNext, onAddToQueue: onAddToQueue))
        .animation(.easeInOut(duration: 0.18), value: isCurrent)
        .modifier(SongRowAccessibility(song: song, isCurrent: isCurrent, onTap: onTap, onMore: onMore))
        .accessibilityAction(named: Text(L10n.playNext), onPlayNext)
        .accessibilityAction(named: Text(L10n.addToQueue), onAddToQueue)
    }

    @ViewBuilder
    private func leading(isCurrent: Bool, isPlaying: Bool) -> some View {
        if let trackNumber {
            ZStack {
                if isCurrent {
                    nowPlayingGlyph(isPlaying: isPlaying, size: 22)
                } else {
                    Text("\(trackNumber)")
                        .font(CollectionsType.body.monospacedDigit())
                        .foregroundStyle(subtitleColor)
                }
            }
            .frame(width: 52, height: 52)
        } else {
            SongRowArtwork(song: song, side: 52, cornerRadius: AppTheme.artCorner)
        }
    }

    private func nowPlayingGlyph(isPlaying: Bool, size: CGFloat) -> some View {
        Image(systemName: isPlaying ? "waveform" : AppSymbol.play)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(activeTint)
            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
            .accessibilityLabel(L10n.nowPlaying)
    }
}

/// The compact row of an artist's song grid (DetailScreen.kt's CompactSongRow): no swipe, so the
/// sideways pager's gesture stays unambiguous.
struct CompactSongRow: View {
    let song: Song
    let palette: ArtworkPalette
    let onTap: () -> Void
    let onMore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            SongRowArtwork(song: song, side: 48, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 0) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: palette.onBackgroundColor)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DownloadedBadge(videoId: song.videoId, tint: palette.accentColor)
            Button {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMore()
        }
        .modifier(SongRowAccessibility(song: song, isCurrent: false, onTap: onTap, onMore: onMore))
    }
}

/// A track row as one VoiceOver element named by its song (``DetailText/songRowLabel(_:)``): the
/// title first, so neither the sleeve number nor the now-playing glyph leads; activating plays it,
/// and the ⋮ menu is a named action.
struct SongRowAccessibility: ViewModifier {
    let song: Song
    let isCurrent: Bool
    let onTap: () -> Void
    let onMore: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DetailText.songRowLabel(song))
            .accessibilityValue(isCurrent ? L10n.nowPlaying : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("songRow")
            .accessibilityAction { onTap() }
            .accessibilityAction(named: Text(L10n.more), onMore)
    }
}

/// A row under "Suggested" (DetailScreen.kt's SuggestedSongRow): the trailing spot a track on the
/// playlist spends on ⋮ goes to adding this one, the point of the row.
struct SuggestedSongRow: View {
    let song: Song
    let palette: ArtworkPalette
    var trailingPadding: CGFloat = CollectionsMetrics.gutter
    let onTap: () -> Void
    let onMore: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            SongRowArtwork(song: song, side: 52, cornerRadius: AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: palette.onBackgroundColor)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            DownloadedBadge(videoId: song.videoId, tint: palette.accentColor)
            Button {
                Haptics.shared.play(.toggleOn)
                onAdd()
            } label: {
                Image(systemName: AppSymbol.plus)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.accentColor)
                    .frame(width: 36, height: 36)
                    .background(palette.accent.withAlpha(0.16).color, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .accessibilityLabel(L10n.addToPlaylist)
            .accessibilityIdentifier("suggested.add")
        }
        .padding(.leading, CollectionsMetrics.gutter)
        .padding(.trailing, trailingPadding)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMore()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(L10n.addToPlaylist), onAdd)
        .accessibilityAction(named: Text(L10n.more), onMore)
    }
}

/// An album card on an artist page (DetailScreen.kt's SectionCard).
struct SectionCard: View {
    let item: ShelfItem
    let palette: ArtworkPalette
    var width: CGFloat? = CollectionsMetrics.shelfCardWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 10)
                }
                .background(palette.elevatedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(item.title)
                .font(CollectionsType.title)
                .foregroundStyle(palette.onBackgroundColor)
                .lineLimit(1)
                .padding(.top, 8)
            Text(item.subtitle)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(1)
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A thin divider inset past a row's artwork, in the page's colour.
struct RowDivider: View {
    var color: Color = Color(.separator)

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 0.5)
            .padding(.leading, CollectionsMetrics.rowDividerInset)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A square cover at a fixed size, clipped to its rounded shape (Compose's `size` + `clip`).
    func artworkFrame(_ side: CGFloat, cornerRadius: CGFloat) -> some View {
        frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// Attaches the UIKit-backed Spotify-style two-stage fast scrubber:
    /// - 3 pt frosted-white hairline while scrolling (auto-fades after 1.3 s idle, hidden over cover).
    /// - Localized 26 pt × (thumb + 24 pt) hot zone that lets short taps pass straight through to
    ///   row `•••` buttons underneath while press-and-hold or vertical drag smoothly expands into a
    ///   7.5 pt frosted gray-white capsule with light haptic and zero SwiftUI `@State` writes.
    func playlistFastScrubber(
        _ bridge: PlaylistScrubberBridge,
        topInset: CGFloat = 8,
        bottomInset: CGFloat = 0,
        trackStartOffset: CGFloat = 0
    ) -> some View {
        scrollIndicators(.hidden, axes: .vertical)
            .overlay(alignment: .trailing) {
                PlaylistTrackScrubberRepresentable(
                    bridge: bridge,
                    topInset: topInset,
                    bottomInset: bottomInset,
                    trackStartOffset: trackStartOffset
                )
                .frame(width: bridge.editingPlaylist ? PlaylistTrackScrubberMetrics.editHitWidth : PlaylistTrackScrubberMetrics.hitZoneWidth)
                .allowsHitTesting(false)
            }
    }
}

/// Shared layout & visual metrics for the Spotify-style two-stage playlist fast scrubber.
enum PlaylistTrackScrubberMetrics {
    /// Enlarged invisible hit area; the painted thumb stays the same width.
    static let hitZoneWidth: CGFloat = 36
    // In the editor the neighbouring 46 points are dedicated to reordering.
    static let editHitWidth: CGFloat = 22
    /// Local expansion above and below the thumb, never the whole scroll track.
    static let hitZoneVerticalPadding: CGFloat = 18
    /// Hairline frosted-white width while scrolling normally.
    static let restWidth: CGFloat = 3.0
    /// Expanded frosted gray-white capsule width while actively dragging (7–8 pt range).
    static let activeWidth: CGFloat = 7.5
    /// Distance from the trailing safe edge to the indicator pill (2–3 pt range).
    static let trailingEdgeInset: CGFloat = 2.5
    static let minThumbHeight: CGFloat = 40.0
    static let maxThumbHeight: CGFloat = 92.0
    static let restOpacity: Float = 0.62
    static let activeOpacity: Float = 0.92
    /// Idle delay before fading out, leaving time to catch the thumb.
    static let idleFadeDelayMs: Int = 2_200
    /// Hold duration before a stationary press on the thumb expands & grabs (short taps pass through).
    static let holdDuration: TimeInterval = 0.09
    /// Minimum vertical movement on the thumb to start dragging immediately.
    static let dragSlop: CGFloat = 3.0
}

/// Plain (non-`@Observable`) UIKit bridge connecting a SwiftUI `ScrollView`'s underlying
/// `UIScrollView` to ``PlaylistTrackScrubberUIView`` with zero SwiftUI view invalidations.
@MainActor
final class PlaylistScrubberBridge {
    nonisolated let editingPlaylist: Bool
    init(editingPlaylist: Bool = false) { self.editingPlaylist = editingPlaylist }

    weak var scrollView: UIScrollView?
    weak var scrubberView: PlaylistTrackScrubberUIView?

    func attach(scrollView: UIScrollView) {
        if self.scrollView !== scrollView {
            self.scrollView = scrollView
        }
        scrubberView?.bind(to: scrollView)
    }

    func attach(scrubber: PlaylistTrackScrubberUIView) {
        scrubber.editingPlaylist = editingPlaylist
        scrubberView = scrubber
        if let scrollView {
            scrubber.bind(to: scrollView)
        }
    }
}

/// Zero-size passive anchor placed inside a `ScrollView`'s content tree to locate its owning
/// `UIScrollView` reliably across iOS versions and portrait/landscape rotations.
struct PlaylistScrollViewAnchor: UIViewRepresentable {
    let bridge: PlaylistScrubberBridge

    func makeUIView(context: Context) -> AnchorUIView {
        let view = AnchorUIView()
        view.bridge = bridge
        return view
    }

    func updateUIView(_ uiView: AnchorUIView, context: Context) {
        uiView.bridge = bridge
        uiView.resolveScrollView()
    }

    final class AnchorUIView: UIView {
        weak var bridge: PlaylistScrubberBridge?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isHidden = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            resolveScrollView()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveScrollView()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bridge?.scrollView == nil {
                resolveScrollView()
            }
        }

        func resolveScrollView() {
            var current = superview
            while let candidate = current {
                if let scrollView = candidate as? UIScrollView {
                    bridge?.attach(scrollView: scrollView)
                    return
                }
                current = candidate.superview
            }
        }
    }
}

/// SwiftUI wrapper for ``PlaylistTrackScrubberUIView``.
private struct PlaylistTrackScrubberRepresentable: UIViewRepresentable {
    let bridge: PlaylistScrubberBridge
    let topInset: CGFloat
    let bottomInset: CGFloat
    let trackStartOffset: CGFloat

    func makeUIView(context: Context) -> PlaylistTrackScrubberUIView {
        let view = PlaylistTrackScrubberUIView()
        view.configure(topInset: topInset, bottomInset: bottomInset, trackStartOffset: trackStartOffset)
        bridge.attach(scrubber: view)
        return view
    }

    func updateUIView(_ uiView: PlaylistTrackScrubberUIView, context: Context) {
        uiView.configure(topInset: topInset, bottomInset: bottomInset, trackStartOffset: trackStartOffset)
        bridge.attach(scrubber: uiView)
    }

    static func dismantleUIView(_ uiView: PlaylistTrackScrubberUIView, coordinator: ()) {
        uiView.detach()
    }
}

/// Custom UIKit gesture recognizer installed on `UIScrollView` that:
/// - Fails IMMEDIATELY in `touchesBegan` for any touch outside the visible thumb's localized
///   `36 pt × (thumb + 36 pt)` box (zero latency to normal list scrolling or tapping).
/// - Fails cleanly in `touchesEnded` for quick taps inside that box, letting short taps pass
///   straight through to `•••` buttons underneath.
/// - Begins immediately on vertical drag (≥ 3 pt) or a brief hold (0.09 s), cancelling the
///   underlying button press and scroll pan to drive smooth 120 Hz UIKit scrubbing.
@MainActor
private final class PlaylistScrubGestureRecognizer: UIGestureRecognizer {
    var shouldAcceptTouch: ((UITouch) -> Bool)?
    private var initialPoint: CGPoint = .zero
    private var holdTask: Task<Void, Never>?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delaysTouchesBegan = false
        cancelsTouchesInView = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard touches.count == 1, let touch = touches.first, shouldAcceptTouch?(touch) == true else {
            state = .failed
            return
        }
        initialPoint = touch.location(in: view?.window)
        holdTask?.cancel()
        let delayMs = Int(PlaylistTrackScrubberMetrics.holdDuration * 1_000)
        holdTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.state == .possible else { return }
            self.state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = touches.first else { return }
        if state == .possible {
            let current = touch.location(in: view?.window)
            let dx = abs(current.x - initialPoint.x)
            let dy = abs(current.y - initialPoint.y)
            if dx > 14 && dx > dy * 1.5 {
                holdTask?.cancel()
                state = .failed
            } else if dy >= PlaylistTrackScrubberMetrics.dragSlop {
                holdTask?.cancel()
                state = .began
            }
        } else if state == .began || state == .changed {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        holdTask?.cancel()
        holdTask = nil
        if state == .began || state == .changed {
            state = .ended
        } else {
            // Short tap inside the thumb box: fail so the tap passes through to `•••` underneath.
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        holdTask?.cancel()
        holdTask = nil
        if state == .began || state == .changed {
            state = .cancelled
        } else {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        holdTask?.cancel()
        holdTask = nil
        initialPoint = .zero
    }
}

/// Pure-UIKit Spotify-style two-stage fast scrubber:
/// - Visual overlay is `isUserInteractionEnabled = false` so taps naturally reach row `•••` buttons.
/// - Attaches ``PlaylistScrubGestureRecognizer`` to the `UIScrollView` to intercept only holds or
///   vertical drags inside the visible thumb's `26 pt × (thumb + 24 pt)` zone.
/// - Expands smoothly `3 pt → 7.5 pt` frosted gray-white capsule + light haptic on grab, drives
///   `UIScrollView.contentOffset.y` and `CALayer` directly with zero SwiftUI `@State` writes.
@MainActor
final class PlaylistTrackScrubberUIView: UIView, UIGestureRecognizerDelegate {
    fileprivate var editingPlaylist = false
    private weak var scrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?
    private var scrubGesture: PlaylistScrubGestureRecognizer?

    private let thumbLayer = CALayer()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)

    private var configuredTopInset: CGFloat = 8
    private var configuredBottomInset: CGFloat = 0
    private var trackStartOffset: CGFloat = 0

    private var isThumbVisible = false
    private var isDragging = false
    private var currentThumbTop: CGFloat = 0
    private var currentThumbHeight: CGFloat = PlaylistTrackScrubberMetrics.minThumbHeight
    private var grabOffsetY: CGFloat = 0
    private var pendingGrabOffsetY: CGFloat = 0
    private var idleFadeTask: Task<Void, Never>?

    private static let restFillColor = UIColor.white.cgColor
    private static let activeFillColor = UIColor(white: 0.92, alpha: 1.0).cgColor

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        isUserInteractionEnabled = false

        thumbLayer.backgroundColor = Self.restFillColor
        thumbLayer.cornerRadius = PlaylistTrackScrubberMetrics.restWidth / 2
        thumbLayer.cornerCurve = .continuous
        thumbLayer.shadowColor = UIColor.black.cgColor
        thumbLayer.shadowOpacity = 0.28
        thumbLayer.shadowRadius = 1.5
        thumbLayer.shadowOffset = .zero
        thumbLayer.opacity = 0
        thumbLayer.actions = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "cornerRadius": NSNull(),
            "opacity": NSNull(),
            "backgroundColor": NSNull(),
        ]
        layer.addSublayer(thumbLayer)
        impactGenerator.prepare()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Never participate in touch hit-testing: taps and vertical scrolls always pass straight
    /// through to the underlying `UIScrollView` and song rows; only `PlaylistScrubGestureRecognizer`
    /// intercepts holds/vertical drags inside the active thumb's localized 36 pt box.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    func configure(topInset: CGFloat, bottomInset: CGFloat, trackStartOffset: CGFloat) {
        let changed = abs(configuredTopInset - topInset) > 0.5
            || abs(configuredBottomInset - bottomInset) > 0.5
            || abs(self.trackStartOffset - trackStartOffset) > 0.5
        configuredTopInset = topInset
        configuredBottomInset = bottomInset
        self.trackStartOffset = trackStartOffset
        if changed {
            syncFromScrollView(isScrollMotion: false)
        }
    }

    func bind(to scrollView: UIScrollView) {
        if self.scrollView === scrollView, offsetObservation != nil {
            syncFromScrollView(isScrollMotion: false)
            return
        }
        detach()
        self.scrollView = scrollView

        let gesture = PlaylistScrubGestureRecognizer(target: self, action: #selector(handleScrub(_:)))
        gesture.delegate = self
        gesture.shouldAcceptTouch = { [weak self] touch in
            self?.isTouchInThumbHotZone(touch) ?? false
        }
        scrollView.addGestureRecognizer(gesture)
        self.scrubGesture = gesture

        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            Self.runOnMain { self?.syncFromScrollView(isScrollMotion: true) }
        }
        contentSizeObservation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            Self.runOnMain { self?.syncFromScrollView(isScrollMotion: false) }
        }
        boundsObservation = scrollView.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            Self.runOnMain { self?.syncFromScrollView(isScrollMotion: false) }
        }
        syncFromScrollView(isScrollMotion: false)
    }

    func detach() {
        idleFadeTask?.cancel()
        idleFadeTask = nil
        if let scrubGesture, let scrollView {
            scrollView.removeGestureRecognizer(scrubGesture)
        }
        scrubGesture = nil
        offsetObservation?.invalidate()
        contentSizeObservation?.invalidate()
        boundsObservation?.invalidate()
        offsetObservation = nil
        contentSizeObservation = nil
        boundsObservation = nil
        scrollView = nil
        isThumbVisible = false
        isDragging = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncFromScrollView(isScrollMotion: false)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        syncFromScrollView(isScrollMotion: false)
    }

    // MARK: - Localized thumb hot-zone & UIGestureRecognizerDelegate

    private func isTouchInThumbHotZone(_ touch: UITouch) -> Bool {
        guard let scrollView, window != nil else { return false }
        let metrics = scrollMetrics(for: scrollView)
        guard metrics.scrollable > 24,
              scrollView.contentOffset.y - metrics.minY >= activationThreshold(),
              isThumbVisible || (thumbLayer.presentation()?.opacity ?? thumbLayer.opacity) > 0.12
        else { return false }
        let pt = touch.location(in: self)
        let rightSafe = max(safeAreaInsets.right, 0)
        let maxX = bounds.width - rightSafe
        let minX = max(0, maxX - PlaylistTrackScrubberMetrics.hitZoneWidth)
        let padY = PlaylistTrackScrubberMetrics.hitZoneVerticalPadding
        let minY = currentThumbTop - padY
        let maxY = currentThumbTop + currentThumbHeight + padY
        guard pt.x >= minX && pt.x <= maxX && pt.y >= minY && pt.y <= maxY else { return false }
        // Keep the visible handle alive while the hold/drag threshold is being recognised.
        // Retain the original grab point so crossing the threshold does not eat finger movement.
        pendingGrabOffsetY = pt.y - currentThumbTop
        isThumbVisible = true
        animateThumbOpacity(to: PlaylistTrackScrubberMetrics.restOpacity, duration: 0.08)
        scheduleIdleFadeOut()
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Only the owning scroll view's pan waits on the scrub recognizer — and for any touch
        // outside the 36 pt thumb box, `PlaylistScrubGestureRecognizer` fails immediately on
        // `touchesBegan` so normal scrolling has zero delay.
        gestureRecognizer === scrubGesture && (otherGestureRecognizer === scrollView?.panGestureRecognizer
            || (editingPlaylist && otherGestureRecognizer is UIPanGestureRecognizer))
    }

    // MARK: - Track geometry & UIKit sync

    private func trackBounds() -> (top: CGFloat, bottom: CGFloat) {
        let top = max(configuredTopInset, safeAreaInsets.top + 8)
        let bottomInset = max(
            configuredBottomInset,
            scrollView?.adjustedContentInset.bottom ?? 0,
            safeAreaInsets.bottom + 8
        )
        let bottom = max(top, bounds.height - bottomInset)
        return (top, bottom)
    }

    private func scrollMetrics(for scrollView: UIScrollView) -> (minY: CGFloat, maxY: CGFloat, scrollable: CGFloat) {
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        return (minY, maxY, maxY - minY)
    }

    private func activationThreshold() -> CGFloat {
        if editingPlaylist { return 0 }
        return trackStartOffset > 1 ? max(trackStartOffset - 24, 60) : 4
    }

    private func syncFromScrollView(isScrollMotion: Bool) {
        guard let scrollView, bounds.height > 1 else {
            setHiddenState(animated: false)
            return
        }
        let metrics = scrollMetrics(for: scrollView)
        guard metrics.scrollable > 24 else {
            if !isDragging { setHiddenState(animated: true) }
            return
        }
        let scrolled = scrollView.contentOffset.y - metrics.minY
        let inTrackRegion = scrolled >= activationThreshold()

        if !isDragging && !inTrackRegion {
            setHiddenState(animated: true)
            return
        }

        let (top, bottom) = trackBounds()
        let trackHeight = bottom - top
        guard trackHeight > PlaylistTrackScrubberMetrics.minThumbHeight else {
            if !isDragging { setHiddenState(animated: false) }
            return
        }

        let visibleRatio = min(max(scrollView.bounds.height / max(scrollView.contentSize.height, 1), 0.06), 1.0)
        let thumbHeight = min(
            max(trackHeight * visibleRatio, PlaylistTrackScrubberMetrics.minThumbHeight),
            min(PlaylistTrackScrubberMetrics.maxThumbHeight, trackHeight)
        )
        let travel = max(trackHeight - thumbHeight, 1)
        let progress = min(max((scrollView.contentOffset.y - metrics.minY) / metrics.scrollable, 0), 1)
        let thumbY = top + progress * travel

        currentThumbHeight = thumbHeight
        currentThumbTop = thumbY

        if !isDragging {
            positionThumb(top: thumbY, height: thumbHeight, width: PlaylistTrackScrubberMetrics.restWidth, fill: Self.restFillColor)
            if editingPlaylist {
                if !isThumbVisible {
                    isThumbVisible = true
                    animateThumbOpacity(to: PlaylistTrackScrubberMetrics.restOpacity, duration: 0)
                }
            } else if isScrollMotion {
                let wasVisible = isThumbVisible
                isThumbVisible = true
                animateThumbOpacity(to: PlaylistTrackScrubberMetrics.restOpacity, duration: wasVisible ? 0.1 : 0.16)
                scheduleIdleFadeOut()
            }
        }
    }

    private func positionThumb(top: CGFloat, height: CGFloat, width: CGFloat, fill: CGColor) {
        let rightSafe = max(safeAreaInsets.right, 0)
        let x = bounds.width - rightSafe - PlaylistTrackScrubberMetrics.trailingEdgeInset - width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumbLayer.frame = CGRect(x: x, y: top, width: width, height: height)
        thumbLayer.cornerRadius = width / 2
        thumbLayer.backgroundColor = fill
        CATransaction.commit()
    }

    private func setHiddenState(animated: Bool) {
        idleFadeTask?.cancel()
        idleFadeTask = nil
        isThumbVisible = false
        if thumbLayer.opacity > 0.001 {
            animateThumbOpacity(to: 0, duration: animated ? 0.18 : 0)
        }
    }

    private func scheduleIdleFadeOut() {
        idleFadeTask?.cancel()
        guard !editingPlaylist else { return }
        idleFadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(PlaylistTrackScrubberMetrics.idleFadeDelayMs))
            guard !Task.isCancelled, let self, !self.isDragging else { return }
            self.isThumbVisible = false
            self.animateThumbOpacity(to: 0, duration: 0.28)
        }
    }

    private func animateThumbOpacity(to target: Float, duration: CFTimeInterval) {
        if duration <= 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            thumbLayer.removeAnimation(forKey: "scrubberOpacity")
            thumbLayer.opacity = target
            CATransaction.commit()
            return
        }
        let from = thumbLayer.presentation()?.opacity ?? thumbLayer.opacity
        guard abs(from - target) > 0.005 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            thumbLayer.opacity = target
            CATransaction.commit()
            return
        }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = from
        anim.toValue = target
        anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumbLayer.opacity = target
        CATransaction.commit()
        thumbLayer.add(anim, forKey: "scrubberOpacity")
    }

    private func animateThumbMorph(toWidth targetWidth: CGFloat, targetOpacity: Float, fill: CGColor, duration: CFTimeInterval) {
        let rightSafe = max(safeAreaInsets.right, 0)
        let targetX = bounds.width - rightSafe - PlaylistTrackScrubberMetrics.trailingEdgeInset - targetWidth
        let targetFrame = CGRect(x: targetX, y: currentThumbTop, width: targetWidth, height: currentThumbHeight)
        let targetRadius = targetWidth / 2

        let presentation = thumbLayer.presentation()
        let fromBounds = presentation?.bounds ?? thumbLayer.bounds
        let fromPosition = presentation?.position ?? thumbLayer.position
        let fromRadius = presentation?.cornerRadius ?? thumbLayer.cornerRadius
        let fromOpacity = presentation?.opacity ?? thumbLayer.opacity

        let toBounds = CGRect(origin: .zero, size: targetFrame.size)
        let toPosition = CGPoint(x: targetFrame.midX, y: targetFrame.midY)

        let group = CAAnimationGroup()
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let boundsAnim = CABasicAnimation(keyPath: "bounds")
        boundsAnim.fromValue = NSValue(cgRect: fromBounds)
        boundsAnim.toValue = NSValue(cgRect: toBounds)

        let posAnim = CABasicAnimation(keyPath: "position")
        posAnim.fromValue = NSValue(cgPoint: fromPosition)
        posAnim.toValue = NSValue(cgPoint: toPosition)

        let radiusAnim = CABasicAnimation(keyPath: "cornerRadius")
        radiusAnim.fromValue = fromRadius
        radiusAnim.toValue = targetRadius

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = fromOpacity
        opacityAnim.toValue = targetOpacity

        group.animations = [boundsAnim, posAnim, radiusAnim, opacityAnim]

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumbLayer.frame = targetFrame
        thumbLayer.cornerRadius = targetRadius
        thumbLayer.opacity = targetOpacity
        thumbLayer.backgroundColor = fill
        CATransaction.commit()
        thumbLayer.add(group, forKey: "scrubberMorph")
    }

    // MARK: - Direct UIKit drag scrubbing

    @objc private func handleScrub(_ gesture: PlaylistScrubGestureRecognizer) {
        guard let scrollView else { return }
        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            let metrics = scrollMetrics(for: scrollView)
            guard isThumbVisible, metrics.scrollable > 24 else { return }
            isDragging = true
            idleFadeTask?.cancel()
            idleFadeTask = nil

            scrollView.setContentOffset(scrollView.contentOffset, animated: false)

            impactGenerator.impactOccurred(intensity: 0.65)
            impactGenerator.prepare()

            grabOffsetY = pendingGrabOffsetY

            animateThumbMorph(
                toWidth: PlaylistTrackScrubberMetrics.activeWidth,
                targetOpacity: PlaylistTrackScrubberMetrics.activeOpacity,
                fill: Self.activeFillColor,
                duration: 0.16
            )
            applyScrub(atY: location.y, scrollView: scrollView)

        case .changed:
            guard isDragging else { return }
            applyScrub(atY: location.y, scrollView: scrollView)

        case .ended, .cancelled, .failed:
            guard isDragging else { return }
            isDragging = false
            let metrics = scrollMetrics(for: scrollView)
            let scrolled = scrollView.contentOffset.y - metrics.minY
            let stillInTrackRegion = metrics.scrollable > 24 && scrolled >= activationThreshold()
            if stillInTrackRegion {
                animateThumbMorph(
                    toWidth: PlaylistTrackScrubberMetrics.restWidth,
                    targetOpacity: PlaylistTrackScrubberMetrics.restOpacity,
                    fill: Self.restFillColor,
                    duration: 0.22
                )
                scheduleIdleFadeOut()
            } else {
                isThumbVisible = false
                animateThumbMorph(
                    toWidth: PlaylistTrackScrubberMetrics.restWidth,
                    targetOpacity: 0,
                    fill: Self.restFillColor,
                    duration: 0.22
                )
            }

        default:
            break
        }
    }

    private func applyScrub(atY y: CGFloat, scrollView: UIScrollView) {
        let metrics = scrollMetrics(for: scrollView)
        guard metrics.scrollable > 1 else { return }
        let (top, bottom) = trackBounds()
        let travel = max((bottom - top) - currentThumbHeight, 1)
        let clampedTop = min(max(y - grabOffsetY, top), top + travel)
        let progress = min(max((clampedTop - top) / travel, 0), 1)
        let targetY = metrics.minY + progress * metrics.scrollable

        currentThumbTop = clampedTop
        scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: targetY)
        positionThumb(top: clampedTop, height: currentThumbHeight, width: PlaylistTrackScrubberMetrics.activeWidth, fill: Self.activeFillColor)
    }

    private nonisolated static func runOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }
}
