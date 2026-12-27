import BitChordCore
import InnerTube
import SwiftUI
import UIKit

// Ports the shelf composables of ui/screens/HomeScreen.kt: SectionHeader, RecentShelf (with its
// list / grid toggle), HeroShelf + HeroCard, Shelf + ShelfCard. Explore's mood pages reuse
// HomeShelfRow and BrowseSectionHeader, as Android reuses Shelf and SectionHeader.

/// `SectionHeader`: a shelf's heading and strapline, both in the app's language where known.
struct BrowseSectionHeader: View {
    let title: String
    var subtitle: String = ""
    /// Only Recents carries a trailing control (its layout toggle).
    var trailing: AnyView?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(ShelfLocalization.title(title))
                    .font(BrowseFont.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                let strapline = ShelfLocalization.subtitle(subtitle)
                if !strapline.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(strapline)
                        .font(BrowseFont.title)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing { trailing }
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 10)
    }
}

/// `Shelf`: a heading over a sideways row of square cards.
struct HomeShelfRow: View {
    let shelf: HomeShelf
    let onOpen: (ShelfItem) -> Void
    /// Nil where a card has nothing behind it to act on (Explore's mood pages).
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                let entries = Self.stableCardEntries(from: shelf.items)
                LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                    ForEach(entries) { entry in
                        HomeShelfCard(item: entry.item)
                            .cardGestures(item: entry.item, onOpen: onOpen, onMenu: onMenu)
                            .prefetchingCovers(after: entry.index, in: shelf.items, ahead: 6, pixels: ArtworkSize.card) { [$0.thumbnailUrl] }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }

    fileprivate struct ShelfCardEntry: Identifiable {
        let id: String
        let index: Int
        let item: ShelfItem
    }

    fileprivate static func stableCardEntries(from items: [ShelfItem]) -> [ShelfCardEntry] {
        var counts: [String: Int] = [:]
        return items.enumerated().map { index, item in
            let base = item.browseId ?? item.videoId ?? "\(item.title)|\(item.subtitle)"
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            let uniqueId = occurrence == 0 ? base : "\(base)#\(occurrence)"
            return ShelfCardEntry(id: uniqueId, index: index, item: item)
        }
    }
}

extension View {
    /// When this shelf appears, starts loading the first cards of the two shelves below it, so a
    /// shelf scrolled up into view has its covers (a sideways row's cards warm each other).
    func prefetchingShelfCovers(after index: Int, in shelves: [HomeShelf]) -> some View {
        prefetchingCovers(after: index, in: shelves, ahead: 2, pixels: ArtworkSize.card) {
            $0.items.prefix(6).map(\.thumbnailUrl)
        }
    }
}

/// `ShelfCard`: square artwork, one-line title, one-line subtitle.
struct HomeShelfCard: View {
    let item: ShelfItem

    private var customPlaylistId: String? {
        guard let browseId = item.browseId, CustomPlaylistCoverStore.canCustomize(browseId: browseId) else { return nil }
        return browseId
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if let playlistId = customPlaylistId {
                PlaylistCoverImage(playlistId: playlistId, fallback: item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 12)
                    .frame(width: BrowseMetrics.shelfCardWidth, height: BrowseMetrics.shelfCardWidth)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            } else {
                CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: BrowseMetrics.shelfCardWidth, cornerRadius: 12)
            }
            Text(item.title)
                .font(BrowseFont.title)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.top, 10)
            Text(ShelfLocalization.cardSubtitle(item.subtitle))
                .font(BrowseFont.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: BrowseMetrics.shelfCardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("shelfCard")
    }
}

/// `HeroShelf`: the lead shelf's big cards, 70% of the page wide so the next one peeks in.
struct HeroShelf: View {
    let shelf: HomeShelf
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: shelf.title, subtitle: shelf.subtitle)
            HeroCardsRow(items: shelf.items, width: width, onOpen: onOpen, onMenu: onMenu)
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

private struct HeroCardsRow: View {
    let items: [ShelfItem]
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        let cardWidth = BrowseMetrics.heroCardWidth(width)
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: BrowseMetrics.cardSpacing) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HeroCard(item: item, width: cardWidth)
                        .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
                        .prefetchingCovers(after: index, in: items, ahead: 2, pixels: ArtworkSize.header) { [$0.thumbnailUrl] }
                }
            }
            .padding(.horizontal, BrowseMetrics.gutter)
        }
        .scrollClipDisabled()
    }
}

/// `HeroCard`: artwork with the caption laid over a dark scrim, as on Apple Music's Listen Now.
struct HeroCard: View {
    let item: ShelfItem
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        // The artwork is square and the card isn't: it fills the card's own frame and is cropped
        // to it, rather than sizing the card.
        Color.clear
            .frame(width: width, height: width / BrowseMetrics.heroCardRatio)
            .overlay { ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.header, cornerRadius: 0) }
            .overlay(alignment: .bottomLeading) { caption }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(shape)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("heroCard")
    }

    private var caption: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(BrowseFont.titleLarge)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !item.subtitle.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(ShelfLocalization.cardSubtitle(item.subtitle))
                        .font(BrowseFont.body)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 34)
            .padding(.bottom, 14)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
    }
}

/// One compact snap target per sleeve. Artwork can extend beyond the target, so the
/// front sleeve stays full size while the shelf behind it reads as a stack.
private enum CoverFlowStyle {
    static let pitchRatio: CGFloat = 0.38
    static let spread: CGFloat = 0.35
    static let maxRotationDegrees: Double = 60
    static let perspective: CGFloat = 0.40
    static let shadowRadius: CGFloat = 10
    static let shadowY: CGFloat = 6
    static let shadowOpacity: Double = 0.36
}

/// The symmetric stack padding makes the first centered sleeve offset zero.
/// Snap in sleeve units, without publishing scroll offsets to SwiftUI.
private struct RecentSleeveSnap: ScrollTargetBehavior {
    let pitch: CGFloat
    let count: Int

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard pitch > 0, count > 0 else { return }
        let last = CGFloat(count - 1)
        let start = min(last, max(0, (context.originalTarget.rect.minX / pitch).rounded()))
        let projected = target.rect.minX / pitch
        let delta = projected - start
        // Resist small flicks, then damp the remaining projected momentum.
        let distance = abs(delta)
        let steps = distance < 0.60 ? CGFloat.zero : min(3, 1 + floor((distance - 0.60) / 1.65))
        let index = min(last, max(0, start + (delta < 0 ? -steps : steps)))
        target.rect.origin.x = index * pitch
    }
}

private struct RecentCoverFlowRow: View {
    let items: [ShelfItem]
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var shelfSpace
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var frontID: String?

    var body: some View {
        let size = min(max(width * 0.66, 210), verticalSize == .compact ? 202 : 268)
        let flat = reduceMotion
        let pitch = flat ? size + 8 : size * CoverFlowStyle.pitchRatio
        let inset = max(0, (width - pitch) / 2)
        let center = width / 2
        let space = shelfSpace
        let entries = HomeShelfRow.stableCardEntries(from: items)
        let front = entries.firstIndex { $0.id == frontID } ?? 0

        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .center, spacing: 0) {
                    ForEach(entries) { entry in
                        let index = entry.index
                        let item = entry.item
                        RecentCoverFlowCard(
                            item: item,
                            slotWidth: size,
                            carouselHeight: size
                        )
                        .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
                        .prefetchingCovers(after: index, in: items, ahead: 3, pixels: ArtworkSize.header) {
                            [Artwork.uncropped($0.thumbnailUrl, maxPixels: ArtworkSize.header, fallbackVideoId: $0.videoId)]
                        }
                        .visualEffect { content, proxy in
                            // A viewport-relative transition would leave several covers flat on iPhone
                            // in landscape. Measure in album steps instead, independent of screen size.
                            let dx = proxy.frame(in: .named(space)).midX - center
                            let steps = flat ? CGFloat.zero : dx / pitch
                            let tilt = sin(min(1, max(-1, steps)) * CGFloat.pi / 2)
                            let depth = tilt * tilt
                            let shade = 0.15 * depth + 0.07 * min(3, max(0, abs(steps) - 1))
                            return content
                                .scaleEffect(1 - 0.19 * depth)
                                .rotation3DEffect(
                                    .degrees(-Double(tilt) * CoverFlowStyle.maxRotationDegrees),
                                    axis: (x: 0, y: 1, z: 0),
                                    perspective: CoverFlowStyle.perspective
                                )
                                .offset(x: tilt * size * CoverFlowStyle.spread, y: depth * size * 0.028)
                                .brightness(-Double(shade))
                        }
                        .frame(width: pitch, height: size)
                        .zIndex(-Double(abs(index - front)))
                        .id(entry.id)
                    }
                }
                .scrollTargetLayout()
                .padding(.top, 8)
                .padding(.bottom, 24)
                .padding(.horizontal, inset)
            }
            .scrollTargetBehavior(RecentSleeveSnap(pitch: pitch, count: entries.count))
            .scrollPosition(id: $frontID, anchor: .center)
            .coordinateSpace(name: space)
            .clipped()
            .onChange(of: entries.first?.id) { old, new in
                // Follow the newest play only at the leading edge. Browsing another
                // album stays anchored to its identity even after a prepend.
                if frontID == nil || frontID == old || !entries.contains(where: { $0.id == frontID }) {
                    withAnimation(flat ? nil : .easeOut(duration: 0.24)) { frontID = new }
                }
            }
            if entries.indices.contains(front) {
                RecentSleeveCaption(item: entries[front].item)
                    .frame(maxWidth: 540)
                    .padding(.horizontal, BrowseMetrics.gutter)
                    .cardGestures(item: entries[front].item, onOpen: onOpen, onMenu: onMenu)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A single, stationary label outside the perspective transform and the reflected image.
private struct RecentSleeveCaption: View {
    let item: ShelfItem
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var resolved: Song? {
        guard settings.preferMusicOnly, let song = item.shelfSong, song.needsOfficialAudioLookup else { return nil }
        return AudioVersionMatchCache.shared.slot(for: song.videoId).resolvedSong
    }

    var body: some View {
        let match = resolved
        let store = CollectionsStore.shared(for: model)
        let original = model.liveRecents.forListener(store.service.listenerKey)
            .first { $0.videoId == item.videoId }
        let historyAlbum = store.history.value?.first { $0.videoId == item.videoId }?.albumName
        let title = match?.title ?? item.title
        let artist = match?.artist ?? ShelfLocalization.cardSubtitle(item.subtitle)
        let album = (match?.albumName ?? original?.albumName ?? historyAlbum ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = album.isEmpty || album == title || artist.contains(album) ? artist : artist + " · " + album
        VStack(spacing: 2) {
            Text("Ag")
                .font(BrowseFont.titleLarge)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    Text(title)
                        .font(BrowseFont.titleLarge)
                        .lineLimit(2)
                        .minimumScaleFactor(0.87)
                        .truncationMode(.tail)
                }
            Text("Ag")
                .font(BrowseFont.body)
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay {
                    Text(detail)
                        .font(BrowseFont.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 66)
        .contentTransition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: title)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: detail)
    }
}

/// Cover Flow card for Listen Now → Recents obeying the exact same `preferMusicOnly` & true
/// natural aspect-ratio rules as `SongRow`, `MiniPlayer`, and `FullPlayer`:
/// - `preferMusicOnly == false`: renders the original YouTube artwork at its true aspect ratio.
/// - `preferMusicOnly == true`: observes ONLY this track's isolated `TrackAudioMatchSlot` and
///   flips smoothly in place to the verified 1:1 official album cover when matched; keeps the
///   original artwork & true aspect ratio (16:9 MV, 1:1 album, or vertical portrait cover) otherwise.
private struct RecentCoverFlowCard: View {
    let item: ShelfItem
    let slotWidth: CGFloat
    let carouselHeight: CGFloat

    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        let preferMusicOnly = settings?.preferMusicOnly ?? false
        if preferMusicOnly, let song = item.shelfSong, song.needsOfficialAudioLookup {
            ProgressiveCoverFlowCard(
                item: item,
                song: song,
                slot: AudioVersionMatchCache.shared.slot(for: song.videoId),
                repository: app?.repository,
                slotWidth: slotWidth,
                carouselHeight: carouselHeight
            )
        } else {
            AdaptiveCoverFlowArtworkCard(
                title: item.title,
                subtitle: item.subtitle,
                rawThumbnailURL: item.thumbnailUrl,
                fallbackVideoId: item.shelfSong?.officialYouTubeFallbackVideoId,
                estimatedWidescreenMV: item.shelfSong?.isWidescreenMVCover ?? Artwork.isYouTubeVideoThumbnail(item.thumbnailUrl),
                slotWidth: slotWidth,
                carouselHeight: carouselHeight
            )
        }
    }
}

private struct ProgressiveCoverFlowCard: View {
    let item: ShelfItem
    let song: Song
    let slot: TrackAudioMatchSlot
    let repository: YTMusicRepository?
    let slotWidth: CGFloat
    let carouselHeight: CGFloat

    var body: some View {
        let matched = slot.resolvedSong
        AdaptiveCoverFlowArtworkCard(
            title: matched?.title ?? item.title,
            subtitle: matched?.artist ?? item.subtitle,
            rawThumbnailURL: matched?.thumbnailUrl ?? item.thumbnailUrl,
            fallbackVideoId: (matched ?? song).officialYouTubeFallbackVideoId,
            estimatedWidescreenMV: (matched ?? song).isWidescreenMVCover,
            slotWidth: slotWidth,
            carouselHeight: carouselHeight
        )
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: matched?.videoId ?? song.videoId)
        .onAppear {
            if slot.resolvedSong == nil, let repository {
                AudioVersionMatchCache.shared.enqueueVisible(song, repository: repository)
            }
        }
        .onDisappear {
            AudioVersionMatchCache.shared.markHidden(song.videoId)
        }
    }
}

/// Renders one Cover Flow card centered inside a uniform `slotWidth × carouselHeight` scroll-snap
/// cell, preserving the image's genuine natural aspect ratio (1:1 square album, 16:9 widescreen MV,
/// or vertical portrait covers like 9:16 / 3:4) with shadow and rounded clip hugging ONLY the
/// rendered artwork bounds.
private struct AdaptiveCoverFlowArtworkCard: View {
    let title: String
    let subtitle: String
    let rawThumbnailURL: String?
    let fallbackVideoId: String?
    let estimatedWidescreenMV: Bool
    let slotWidth: CGFloat
    let carouselHeight: CGFloat

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var image: UIImage?
    @State private var loadedURL: URL?

    private var activeURL: URL? {
        Artwork.uncropped(rawThumbnailURL, maxPixels: ArtworkSize.header, fallbackVideoId: fallbackVideoId)
            .flatMap(URL.init(string:))
    }

    private func currentImage(for url: URL?) -> UIImage? {
        if let image, loadedURL == url { return image }
        guard let url else { return nil }
        if let hit = ArtworkImageCache.shared.memoryImage(for: url, pixels: ArtworkSize.header) {
            return hit
        }
        for fallback in Artwork.youtubeFallbackURLs(for: url) {
            if let hit = ArtworkImageCache.shared.memoryImage(for: fallback, pixels: ArtworkSize.header) {
                return hit
            }
        }
        return nil
    }

    private func resolvedSize(for shown: UIImage?, url: URL?) -> CGSize {
        let ratio: CGFloat
        if let shown, shown.size.width > 0, shown.size.height > 0 {
            if Artwork.isLetterboxedYouTube4x3(
                width: Double(shown.size.width),
                height: Double(shown.size.height),
                urlString: url?.absoluteString ?? rawThumbnailURL
            ) {
                // 4:3 YouTube fallback frame (`sddefault`/`hqdefault`): snap container to 16:9 so
                // `.fill` slices off ONLY baked-in top/bottom black bars without cropping faces.
                ratio = 16.0 / 9.0
            } else {
                // Preserve genuine natural aspect ratio (portrait 9:16, 3:4, square 1:1, or 16:9).
                ratio = min(max(shown.size.width / shown.size.height, 0.54), 1.85)
            }
        } else {
            ratio = estimatedWidescreenMV ? (16.0 / 9.0) : 1.0
        }

        let minPortraitWidth = max(carouselHeight * 0.56, 136)
        if ratio >= 0.92 && ratio <= 1.08 {
            return CGSize(width: slotWidth, height: carouselHeight)
        } else if ratio > 1.08 {
            // Landscape / 16:9 MV: fit within uniform `slotWidth`, scale height proportionally,
            // and center vertically inside the carousel band (zero horizontal snap bloat).
            let w = slotWidth
            let h = min(max(w / ratio, carouselHeight * 0.54), carouselHeight)
            return CGSize(width: w.rounded(), height: h.rounded())
        } else {
            // Portrait album (9:16 / 3:4): keep full `carouselHeight`, scale width proportionally,
            // and center horizontally inside the uniform snap slot.
            let h = carouselHeight
            let w = min(max(h * ratio, minPortraitWidth), slotWidth)
            return CGSize(width: w.rounded(), height: h.rounded())
        }
    }

    var body: some View {
        let url = activeURL
        let shown = currentImage(for: url)
        let cardSize = resolvedSize(for: shown, url: url)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        Color.clear
            .frame(width: slotWidth, height: carouselHeight)
            .overlay(alignment: .center) {
                Group {
                    if let shown {
                        Image(uiImage: shown)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .transition(.opacity)
                    } else {
                        Color(.secondarySystemFill)
                            .overlay {
                                Image(systemName: AppSymbol.musicNote)
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                    }
                }
                .frame(width: cardSize.width, height: cardSize.height)
                .clipped()
                .clipShape(shape)
                .overlay {
                    // A thin bevel and a narrow hinge catch the light without tinting the art.
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.48), .white.opacity(0.09), .black.opacity(0.42)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ), lineWidth: 1
                    )
                    LinearGradient(
                        colors: [.black.opacity(0.22), .white.opacity(0.19), .black.opacity(0.12), .clear],
                        startPoint: .leading, endPoint: .trailing
                    )
                    .frame(width: 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipShape(shape)
                }
                .background(alignment: .bottom) {
                    if let shown, !reduceTransparency {
                        // Reflect just the lower edge of the cached artwork.
                        Image(uiImage: shown)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: cardSize.width, height: cardSize.height)
                            .clipShape(shape)
                            .scaleEffect(x: 1, y: -1)
                            .frame(height: 20, alignment: .top)
                            .clipped()
                            .mask(LinearGradient(
                                colors: [.white.opacity(0.27), .clear],
                                startPoint: .top, endPoint: .bottom
                            ))
                            .offset(y: 22)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .shadow(
                    color: .black.opacity(CoverFlowStyle.shadowOpacity),
                    radius: CoverFlowStyle.shadowRadius,
                    x: 0,
                    y: CoverFlowStyle.shadowY
                )
                .shadow(color: .black.opacity(0.16), radius: 4, x: 0, y: 2)
                .contentShape(shape)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(ShelfLocalization.cardSubtitle(subtitle)))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("heroCard")
            .task(id: url) {
                guard let url else {
                    image = nil
                    loadedURL = nil
                    return
                }
                if loadedURL == url, image != nil { return }
                var fetched = await ArtworkImageCache.shared.image(for: url, pixels: ArtworkSize.header)
                if fetched == nil, !Task.isCancelled {
                    for fallback in Artwork.youtubeFallbackURLs(for: url) {
                        if let hit = await ArtworkImageCache.shared.image(for: fallback, pixels: ArtworkSize.header) {
                            fetched = hit
                            break
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.22)) {
                    image = fetched
                    loadedURL = url
                }
            }
    }
}

/// `RecentShelf`: the listener's history, as four-track columns scrolling sideways (the artist
/// page's Top songs treatment) or as big cards; the heading's button flips between the two and
/// the choice is remembered.
struct RecentShelf: View {
    let shelf: HomeShelf
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    @Environment(AppSettings.self) private var settings
    private static let tracksPerColumn = 4

    var body: some View {
        let isList = settings.homeRecentsViewType == .list
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: shelf.title, subtitle: shelf.subtitle, trailing: AnyView(toggle(isList: isList)))
            if isList {
                let columnWidth = BrowseMetrics.trackColumnWidth(width)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: 0) {
                                ForEach(Array(column.enumerated()), id: \.offset) { _, item in
                                    RecentTrackRow(item: item, onOpen: onOpen, onMenu: onMenu)
                                }
                            }
                            .frame(width: columnWidth, alignment: .top)
                        }
                    }
                    .padding(.horizontal, BrowseMetrics.gutter)
                }
                // A free-scrolling row, as HomeScreen.kt's plain LazyRow (no snapping).
                .scrollClipDisabled()
            } else {
                RecentCoverFlowRow(items: shelf.items, width: width, onOpen: onOpen, onMenu: onMenu)
            }
        }
        .padding(.bottom, isList ? BrowseMetrics.shelfBottom : max(BrowseMetrics.shelfBottom - 12, 8))
    }

    private var columns: [[ShelfItem]] {
        stride(from: 0, to: shelf.items.count, by: Self.tracksPerColumn).map {
            Array(shelf.items[$0..<min($0 + Self.tracksPerColumn, shelf.items.count)])
        }
    }

    private func toggle(isList: Bool) -> some View {
        Button {
            Haptics.shared.play(.select)
            settings.homeRecentsViewType = isList ? .grid : .list
        } label: {
            Image(systemName: isList ? AppSymbol.gridView : AppSymbol.listView)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isList ? L10n.switchToGridView : L10n.switchToListView)
        .accessibilityIdentifier("home.recentsLayout")
    }
}

/// `RecentTrackRow`: a compact track row with a More button (the long-press menu).
private struct RecentTrackRow: View {
    let item: ShelfItem
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            if let song = item.shelfSong {
                SongRowArtwork(song: song, side: 48, cornerRadius: 7)
            } else {
                CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.row, width: 48, cornerRadius: 7)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onMenu {
                Button {
                    onMenu(item)
                } label: {
                    Image(systemName: AppSymbol.more)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.more)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onOpen(item) }
        .onLongPressGesture(minimumDuration: 0.4) { onMenu?(item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen(item) }
        .accessibilityActions {
            if let onMenu, item.hasCardMenu {
                Button(L10n.more) { onMenu(item) }
            }
        }
        .accessibilityIdentifier("recentTrack")
    }
}

extension View {
    /// Tap opens a card; holding it (Android's `combinedClickable` long click) opens its menu.
    func cardGestures(item: ShelfItem, onOpen: @escaping (ShelfItem) -> Void, onMenu: ((ShelfItem) -> Void)?) -> some View {
        self
            .contentShape(Rectangle())
            .onTapGesture { onOpen(item) }
            .onLongPressGesture(minimumDuration: 0.4) { onMenu?(item) }
            .accessibilityAction { onOpen(item) }
            .accessibilityActions {
                // Only where holding the card opens something: not on a mood page's cards, and
                // not on an artist (MainActivity's onBrowseLongPress skips artists).
                if let onMenu, item.hasCardMenu {
                    Button(L10n.more) { onMenu(item) }
                }
            }
    }
}

extension ShelfItem {
    /// Whether holding the card opens a menu: a track's, or an album's / playlist's (never an
    /// artist's), as BrowseNavigator.openCardMenu decides.
    var hasCardMenu: Bool {
        if shelfSong != nil { return true }
        guard let page = shelfBrowseItem else { return false }
        return page.type != .artist
    }
}
