import BitChordCore
import Canvas
import Observation
import SwiftUI
import Theming
import UIKit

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
            .contentMargins(.bottom, detailBottomInset(bottomInset: reported, isPlaying: player.currentSong != nil),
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
    /// Safe-area top inset so stretchy pull-down measures displacement from the physical top edge
    /// (`minY + topInset > 0`) and sizes the top legibility scrim above status bar / nav buttons.
    var topInset: CGFloat = 0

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
    var identifier: String?
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(haptic)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// The Play control (DetailScreen.kt's PlayPill): a fixed white surface with black content so the
/// primary action survives every palette. Releases use the icon-only circle; the artist keeps the
/// labelled pill.
struct PlayPill: View {
    var iconOnly = false
    var size: CGFloat = 50
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.shared.play(.resume)
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: AppSymbol.play)
                    .font(.system(size: iconOnly ? size * 0.4 : 17, weight: .bold))
                if !iconOnly {
                    Text(L10n.play).font(CollectionsType.title)
                }
            }
            .foregroundStyle(.black)
            .frame(width: iconOnly ? size : nil, height: size)
            .padding(.horizontal, iconOnly ? 0 : 32)
            .background(Color.white, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.play)
        .accessibilityIdentifier("detail.play")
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
    /// Trailing padding clear of any right-edge fast-scroll thumb so the `•••` button never
    /// overlaps the scrollbar's touch zone.
    var trailingPadding: CGFloat = CollectionsMetrics.gutter
    let onTap: () -> Void
    let onMore: () -> Void

    @Environment(PlayerController.self) private var player

    var body: some View {
        let isCurrent = player.currentSong?.isSameTrackAs(song) == true
        let isPlaying = isCurrent && player.isPlaying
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
        .modifier(SwipeToQueue(enabled: swipeToQueue, playNext: player.settings.swipeToPlayNext) {
            player.queueFromSwipe(song)
        })
        .animation(.easeInOut(duration: 0.2), value: isCurrent)
        .modifier(SongRowAccessibility(song: song, isCurrent: isCurrent, onTap: onTap, onMore: onMore))
        .accessibilityAction(named: Text(player.settings.swipeToPlayNext ? L10n.playNext : L10n.addToQueue)) {
            player.queueFromSwipe(song)
        }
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
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner, preserveAspectRatio: true)
                .frame(width: 52, height: 52)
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
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 7, preserveAspectRatio: true)
                .frame(width: 48, height: 48)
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
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner, preserveAspectRatio: true)
                .frame(width: 52, height: 52)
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

    /// Attaches the UIKit-backed Plan A fast scrubber (hairline frosted-white 3pt indicator with
    /// a 36pt transparent drag zone, smooth expansion to 6.5pt + light haptic on grab, and zero
    /// SwiftUI `@State` writes during scroll or scrub).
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
                .frame(width: PlaylistTrackScrubberMetrics.hitZoneWidth)
            }
    }
}

/// Shared layout & visual metrics for the Plan A playlist fast scrubber.
enum PlaylistTrackScrubberMetrics {
    /// Transparent right-edge drag hot zone (32–40 pt range).
    static let hitZoneWidth: CGFloat = 36
    /// Trailing padding on song rows so the `•••` button's 36×44 pt touch target stays cleanly
    /// separated from the 36 pt right-edge scrubber hot zone.
    static let rowTrailingClearance: CGFloat = 38
    /// Hairline frosted-white width at rest.
    static let restWidth: CGFloat = 3.0
    /// Expanded width while actively dragging.
    static let activeWidth: CGFloat = 6.5
    /// Distance from the trailing safe edge to the indicator pill.
    static let trailingEdgeInset: CGFloat = 3.0
    static let minThumbHeight: CGFloat = 44.0
    static let maxThumbHeight: CGFloat = 96.0
    static let restOpacity: Float = 0.62
    static let idleOpacity: Float = 0.44
    static let activeOpacity: Float = 0.92
}

/// Plain (non-`@Observable`) UIKit bridge connecting a SwiftUI `ScrollView`'s underlying
/// `UIScrollView` to ``PlaylistTrackScrubberUIView`` with zero SwiftUI view invalidations.
@MainActor
final class PlaylistScrubberBridge {
    weak var scrollView: UIScrollView?
    weak var scrubberView: PlaylistTrackScrubberUIView?

    func attach(scrollView: UIScrollView) {
        if self.scrollView !== scrollView {
            self.scrollView = scrollView
        }
        scrubberView?.bind(to: scrollView)
    }

    func attach(scrubber: PlaylistTrackScrubberUIView) {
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

/// Pure-UIKit Plan A fast scrubber:
/// - Draws an Apple Music-style 3 pt hairline frosted-white pill via `CALayer`.
/// - Stays completely hidden & non-interactive while over the header/cover or non-scrollable.
/// - Exposes a 36 pt transparent touch zone along the song rows (respecting safe areas).
/// - Expands smoothly to 6.5 pt with a single light haptic on touch and writes directly to
///   `UIScrollView.contentOffset.y` at 60/120 Hz without mutating any SwiftUI `@State`.
@MainActor
final class PlaylistTrackScrubberUIView: UIView {
    private weak var scrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?

    private let thumbLayer = CALayer()
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private lazy var scrubGesture: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleScrub(_:)))
        gesture.minimumPressDuration = 0.01
        gesture.allowableMovement = .greatestFiniteMagnitude
        gesture.cancelsTouchesInView = true
        gesture.delaysTouchesBegan = false
        return gesture
    }()

    private var configuredTopInset: CGFloat = 8
    private var configuredBottomInset: CGFloat = 0
    private var trackStartOffset: CGFloat = 0

    private var canInteract = false
    private var isDragging = false
    private var currentThumbTop: CGFloat = 0
    private var currentThumbHeight: CGFloat = PlaylistTrackScrubberMetrics.minThumbHeight
    private var grabOffsetY: CGFloat = 0
    private var idleDimTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        isExclusiveTouch = true

        thumbLayer.backgroundColor = UIColor.white.cgColor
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
        ]
        layer.addSublayer(thumbLayer)

        addGestureRecognizer(scrubGesture)
        impactGenerator.prepare()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        idleDimTask?.cancel()
        idleDimTask = nil
        offsetObservation?.invalidate()
        contentSizeObservation?.invalidate()
        boundsObservation?.invalidate()
        offsetObservation = nil
        contentSizeObservation = nil
        boundsObservation = nil
        scrollView = nil
        canInteract = false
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

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard canInteract else { return false }
        let rightSafe = max(safeAreaInsets.right, 0)
        let maxX = bounds.width - rightSafe
        let minX = max(0, maxX - PlaylistTrackScrubberMetrics.hitZoneWidth)
        let (top, bottom) = trackBounds()
        guard bottom > top else { return false }
        return point.x >= minX && point.x <= maxX && point.y >= top && point.y <= bottom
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
        trackStartOffset > 1 ? max(trackStartOffset - 24, 60) : 4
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

        let wasInteractive = canInteract
        canInteract = true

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
            positionThumb(top: thumbY, height: thumbHeight, width: PlaylistTrackScrubberMetrics.restWidth)
            if !wasInteractive || isScrollMotion {
                animateThumbOpacity(to: PlaylistTrackScrubberMetrics.restOpacity, duration: wasInteractive ? 0.12 : 0.18)
                scheduleIdleDim()
            }
        }
    }

    private func positionThumb(top: CGFloat, height: CGFloat, width: CGFloat) {
        let rightSafe = max(safeAreaInsets.right, 0)
        let x = bounds.width - rightSafe - PlaylistTrackScrubberMetrics.trailingEdgeInset - width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumbLayer.frame = CGRect(x: x, y: top, width: width, height: height)
        thumbLayer.cornerRadius = width / 2
        CATransaction.commit()
    }

    private func setHiddenState(animated: Bool) {
        idleDimTask?.cancel()
        idleDimTask = nil
        canInteract = false
        if thumbLayer.opacity > 0.001 {
            animateThumbOpacity(to: 0, duration: animated ? 0.16 : 0)
        }
    }

    private func scheduleIdleDim() {
        idleDimTask?.cancel()
        idleDimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1_600))
            guard !Task.isCancelled, let self, self.canInteract, !self.isDragging else { return }
            self.animateThumbOpacity(to: PlaylistTrackScrubberMetrics.idleOpacity, duration: 0.32)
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

    private func animateThumbWidth(to targetWidth: CGFloat, targetOpacity: Float, duration: CFTimeInterval) {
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
        CATransaction.commit()
        thumbLayer.add(group, forKey: "scrubberExpand")
    }

    // MARK: - Direct UIKit drag scrubbing

    @objc private func handleScrub(_ gesture: UILongPressGestureRecognizer) {
        guard let scrollView else { return }
        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            let metrics = scrollMetrics(for: scrollView)
            guard canInteract, metrics.scrollable > 24 else { return }
            isDragging = true
            idleDimTask?.cancel()
            idleDimTask = nil

            // Halt any running scroll deceleration before taking manual control.
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)

            impactGenerator.impactOccurred(intensity: 0.65)
            impactGenerator.prepare()

            let nearThumb = location.y >= currentThumbTop - 28 && location.y <= currentThumbTop + currentThumbHeight + 28
            if nearThumb {
                grabOffsetY = min(max(location.y - currentThumbTop, 0), currentThumbHeight)
            } else {
                grabOffsetY = currentThumbHeight / 2
                applyScrub(atY: location.y, scrollView: scrollView)
            }

            animateThumbWidth(
                to: PlaylistTrackScrubberMetrics.activeWidth,
                targetOpacity: PlaylistTrackScrubberMetrics.activeOpacity,
                duration: 0.16
            )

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
                animateThumbWidth(
                    to: PlaylistTrackScrubberMetrics.restWidth,
                    targetOpacity: PlaylistTrackScrubberMetrics.restOpacity,
                    duration: 0.22
                )
                scheduleIdleDim()
            } else {
                canInteract = false
                animateThumbWidth(
                    to: PlaylistTrackScrubberMetrics.restWidth,
                    targetOpacity: 0,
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
        positionThumb(top: clampedTop, height: currentThumbHeight, width: PlaylistTrackScrubberMetrics.activeWidth)
    }

    private nonisolated static func runOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }
}
