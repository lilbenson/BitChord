import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming
import UIKit

/// An album or playlist page (ports ui/screens/DetailScreen.kt's release half, placed the way
/// MainActivity.kt places it).
///
/// The page paints itself in the artwork's colours: the wash behind everything, the sleeve across
/// the top running up under the bar, and glass across the join so the two read as one surface.
/// Under the sleeve: the title, the credit (tap → the artist), the metadata line and the circles —
/// save to library (signed in, where YouTube offers it), Shuffle, Play, search this list, More (the
/// release's actions sheet). Then the About block (albums), the track list — filtered live by the
/// search field, reordered by the bar's sort button, album rows numbered by the sleeve — and a
/// playlist's Suggested songs with their add buttons.
struct AlbumPlaylistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @State private var searching = false
    @State private var query = ""
    /// Whether the header has gone under the bar, read only by ``DetailBar``: it flips mid-scroll,
    /// and read here it would rebuild the whole track list each time it did.
    @State private var bar = DetailBarState()
    @State private var trackList = ViewMemo<DetailTrackList.Input, DetailTrackList>()
    @State private var stableRowsMemo = ViewMemo<[Song], [StableTrackRow]>()
    /// The album's looping clip over the sleeve, when its label published one.
    @State private var canvas: CanvasArtwork?
    @State private var highlightedRowId: String?
    @State private var pendingScrollRowId: String?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var showingReorderSheet = false
    @State private var reorderFocusSong: Song?
    @State private var scrubberBridge = PlaylistScrubberBridge()
    /// The search field's frame in `.named("detail")`, kept in plain storage (not observed) so a
    /// field moving with the scroll never rebuilds the page; read only by the outside-tap check.
    @State private var searchFieldFrame = SearchFieldFrameBox()
    @FocusState private var searchFocused: Bool

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    private var page: DetailPage {
        store.page(browseId) ?? DetailPage(
            browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
            thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: type
        )
    }

    private var type: BrowseType { BrowseType.of(browseId: browseId, fallback: seed?.type ?? .playlist) }

    private var isPlaylist: Bool { type == .playlist }

    var body: some View {
        let page = page
        let paletteArtwork: String? = (isPlaylist ? CustomPlaylistCoverStore.shared.artworkURLString(for: browseId) : nil) ?? page.thumbnailUrl
        ArtworkPaletteReader(artwork: paletteArtwork) { palette in
            GeometryReader { proxy in
                content(page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top,
                        bottomInset: proxy.safeAreaInsets.bottom)
            }
            // Named outside the scroll view: named on it, the space scrolls with the content and the
            // header's reading never moves.
            .coordinateSpace(name: "detail")
            .background(ArtworkWash(palette: palette).transaction { $0.animation = nil })
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .modifier(DetailBar(state: bar, title: page.title, searching: searching))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: browseId) {
            // A partial list is not a cache hit. Store owns the continuation job so navigating
            // away, reopening, or rotating cannot silently stop after the first 100/200 rows.
            await store.ensurePage(browseId, seed: seed, type: type)
        }
        .task(id: CanvasQuery(type: page.type, title: page.title, credit: credit(of: page), enabled: canvasAllowed,
                              spotifyFirst: settings.prioritizeSpotifyCanvas)) {
            await loadCanvas(page: page)
        }
        .task(id: OtherAlbumsQuery(type: page.type, browseId: browseId, artistId: primaryArtistId(of: page), artistName: credit(of: page))) {
            guard page.type == .album else { return }
            let name = credit(of: page)
            let artistId = primaryArtistId(of: page)
            guard (artistId != nil && !(artistId?.isEmpty ?? true)) || !name.isEmpty else { return }
            await store.loadArtistOtherAlbumsIfNeeded(artistId: artistId, artistName: name)
        }
        .onChange(of: store.pendingReorderFocus) { _, request in
            handleReorderFocusRequest(request)
        }
        .onDisappear {
            highlightClearTask?.cancel()
        }
        .sheet(isPresented: $showingReorderSheet) {
            PlaylistReorderSheet(
                item: BrowseItem(
                    browseId: browseId,
                    title: page.title,
                    subtitle: page.subtitle,
                    thumbnailUrl: page.thumbnailUrl,
                    type: page.type
                ),
                focusSong: reorderFocusSong
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.detail")
    }

    // MARK: - Content

    @ViewBuilder
    private func content(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> some View {
        let isLandscape = size.width > size.height && size.width >= 560
        let tracks = trackList.value(for: DetailTrackList.Input(songs: page.songs.value ?? [], suggested: page.suggestedSongs,
                                                                sort: settings.detailSongSort(for: browseId), query: query),
                                     DetailTrackList.init)
        let suggested = tracks.suggested
        // Every row qualifies on a page that is itself a reading of this device, where the badge
        // would say nothing.
        let downloadedTint: Color? = LocalBrowseID.isLocal(browseId) ? nil : palette.accentColor

        // Single unified tree across portrait and landscape: `ScrollViewReader`, `ScrollView`, and
        // `LazyVStack` keep the exact same structural identity during rotation so SwiftUI never
        // tears down or rebuilds the track list, eliminating the ~0.5s post-rotation scroll lag.
        HStack(alignment: .top, spacing: 0) {
            if isLandscape {
                landscapeSidebar(page: page, palette: palette, size: size, bottomInset: bottomInset, tracks: tracks)
                Rectangle()
                    .fill(palette.dividerColor.opacity(0.6))
                    .frame(width: 0.5)
                    .padding(.vertical, 12)
            }

            sharedTrackListPane(
                isLandscape: isLandscape,
                page: page,
                palette: palette,
                size: size,
                topInset: topInset,
                bottomInset: bottomInset,
                tracks: tracks,
                suggested: suggested,
                downloadedTint: downloadedTint
            )
        }
        .contentShape(Rectangle())
        .animation(nil, value: isLandscape)
        .transaction { $0.animation = nil }
        // Tap outside the search field (landscape cover pane, list blank space, rows) puts the
        // keyboard away, and closes an empty search. Simultaneous, so rows and buttons still act;
        // only armed while the search is open.
        .simultaneousGesture(
            SpatialTapGesture(coordinateSpace: NamedCoordinateSpace.named("detail")).onEnded { value in
                handleOutsideSearchTap(at: value.location)
            },
            including: searching ? .all : .subviews
        )
        .onChange(of: isLandscape) { _, landscape in
            if landscape, bar.scrolled {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { bar.scrolled = false }
            }
        }
    }

    /// Native iPadOS / macOS Apple Music fixed left pane (~36% width) shown beside the shared track
    /// list when in landscape orientation.
    private func landscapeSidebar(page: DetailPage, palette: ArtworkPalette, size: CGSize, bottomInset: CGFloat,
                                  tracks: DetailTrackList) -> some View {
        let compact = size.height < 480
        let leftWidth = min(max(size.width * 0.36, 220), 340)
        let maxArtFromHeight = max(110, size.height - (compact ? 148 : 196))
        let artSide = min(leftWidth - 28, maxArtFromHeight)
        let display = headerDisplay(page: page, songs: tracks.sorted, playtime: tracks.playtime)

        return VStack(spacing: 0) {
            landscapeArtwork(page: page, palette: palette, side: artSide)
            Text(page.title)
                .font(compact ? CollectionsType.titleLarge : CollectionsType.headline)
                .foregroundStyle(palette.onBackgroundColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.top, compact ? 10 : 14)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.title")
            if !display.credit.isEmpty {
                creditLine(display.credit, artist: display.tappableArtist, palette: palette)
                    .padding(.top, 2)
            }
            if !display.meta.isEmpty {
                Text(display.meta)
                    .font(CollectionsType.labelSmall)
                    .tracking(0.6)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
                    .padding(.top, 3)
            }
            if !tracks.sorted.isEmpty {
                actionRow(page: page, songs: tracks.sorted, compact: compact)
                    .padding(.top, compact ? 10 : 14)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, max(8, bottomInset))
        .frame(width: leftWidth)
        .frame(maxHeight: .infinity, alignment: .center)
        // Blank parts of the cover pane count as "outside the search field" taps.
        .contentShape(Rectangle())
    }

    /// Shared `ScrollView` + `LazyVStack` mounted identically in both portrait and landscape so
    /// orientation changes never destroy or recreate the underlying `UIScrollView` or visible rows.
    private func sharedTrackListPane(isLandscape: Bool, page: DetailPage, palette: ArtworkPalette, size: CGSize,
                                     topInset: CGFloat, bottomInset: CGFloat, tracks: DetailTrackList,
                                     suggested: [Song], downloadedTint: Color?) -> some View {
        let artHeight = detailArtHeight(size: size, isArtist: false)
        let listBottomInset: CGFloat
        if isLandscape {
            listBottomInset = max(20, bottomInset + 12)
        } else if page.type == .album {
            // Trim excess empty space below an album's tracklist / other-albums shelf while
            // preserving comfortable clearance above the floating MiniPlayer + TabBar.
            listBottomInset = max(0, (player.hasCurrentSong ? 168 : 112) - bottomInset)
        } else {
            listBottomInset = detailBottomInset(bottomInset: bottomInset, isPlaying: player.hasCurrentSong)
        }
        let artistName = credit(of: page)
        let otherAlbums: [ShelfItem] = page.type == .album && !(searching && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? store.cachedOtherAlbums(
                artistId: primaryArtistId(of: page),
                artistName: artistName,
                excludingAlbumId: browseId,
                excludingTitle: page.title
            )
            : []

        return ScrollViewReader { reader in
            ScrollView {
                // The portrait header sits outside the lazy stack so it continues reporting scroll
                // geometry while visible, whereas `LazyVStack` stays at the exact same structural
                // slot across both orientations.
                VStack(spacing: 0) {
                    if !isLandscape {
                        header(page: page, palette: palette, artHeight: artHeight, topInset: topInset,
                               isLandscape: isLandscape, songs: tracks.sorted, playtime: tracks.playtime)
                            .id("header")
                    }
                    // Hosted in a plain VStack (outside LazyVStack) so SwiftUI reliably runs the
                    // fade + slide collapse transition in both portrait and landscape while the
                    // LazyVStack below keeps its structural identity across rotations.
                    VStack(spacing: 0) {
                        if searching {
                            DetailSearchField(query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch)
                                .padding(.top, isLandscape ? 8 : 12)
                                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("detail")) }) {
                                    searchFieldFrame.rect = $0
                                }
                                .onDisappear { searchFieldFrame.rect = .zero }
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .id("search")
                    .clipped()
                    LazyVStack(spacing: 0) {
                        if page.type == .album, let description = page.description, !description.isEmpty {
                            AboutSection(title: L10n.aboutAlbum, text: description, palette: palette)
                                .padding(.top, isLandscape ? 8 : 0)
                                .padding(.bottom, 12)
                        }
                        trackRows(page: page, palette: palette, queue: tracks.rows, allSorted: tracks.sorted, numbers: tracks.numbers, downloadedTint: downloadedTint)
                        if !searching, page.type == .playlist, store.pagesNeedingRetry.contains(browseId) {
                            Button {
                                Task { await store.ensurePage(browseId, seed: seed, type: type) }
                            } label: {
                                Label(L10n.zh("歌單可能尚未載入完整，繼續載入", en: "Playlist may be incomplete. Retry loading"), systemImage: "arrow.clockwise")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(palette.onBackgroundVariantColor)
                                    .padding(.vertical, 14)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("detail.retryPlaylist")
                        }
                        if !suggested.isEmpty {
                            DetailSectionHeading(title: L10n.suggested, palette: palette)
                            ForEach(Array(suggested.enumerated()), id: \.element.videoId) { index, song in
                                SuggestedSongRow(song: song, palette: palette) {
                                    player.play(suggested, startAt: index, source: source(page))
                                } onMore: {
                                    openSongMenu(song, page: page)
                                } onAdd: {
                                    Task { await store.addSuggestedSong(browseId, song: song) }
                                }
                                .prefetchingCovers(after: index, in: suggested) { [$0.thumbnailUrl] }
                                if index < suggested.count - 1 { RowDivider(color: palette.dividerColor) }
                            }
                        }
                        if !otherAlbums.isEmpty {
                            moreFromArtistSection(artistName: artistName, items: otherAlbums, palette: palette)
                                .padding(.top, 22)
                                .padding(.bottom, 8)
                        }
                    }
                    .padding(.top, isLandscape ? 4 : 0)
                }
                // The content tree runs with animations off (rotation); the search slot's arrival
                // and departure re-enable their own fade + slide here, identical in both
                // orientations, with the track rows below gliding smoothly into place.
                .animation(Self.searchMotion, value: searching)
                .padding(.bottom, listBottomInset)
                .background(PlaylistScrollViewAnchor(bridge: scrubberBridge))
            }
            // Plan A UIKit-backed fast scrubber: hairline frosted-white pill flush to the trailing
            // edge with a 36 pt transparent drag zone, visible only past the cover / header and
            // driving UIScrollView.contentOffset directly without touching SwiftUI @State.
            .playlistFastScrubber(
                scrubberBridge,
                topInset: isLandscape ? 10 : topInset + 10,
                bottomInset: listBottomInset + 8,
                trackStartOffset: isLandscape ? 0 : max(artHeight + detailHeaderDrop - topInset, 0)
            )
            .ignoresSafeArea(edges: isLandscape ? [] : .top)
            // While searching or in landscape split-pane, rows scroll directly under the bar so the
            // bar uses a soft edge; in portrait at rest the artwork header runs cleanly under it.
            .topScrollEdge(hidden: !searching && !isLandscape)
            .softBottomScrollEdge()
            .trackBottomChromeScroll()
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .top) {
                // Soft persistent top scrim while the translucent navigation bar sits over portrait
                // artwork so status bar time, battery, back and sort buttons remain legible.
                if !isLandscape && !bar.scrolled && !searching {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.38), location: 0),
                        .init(color: .black.opacity(0.16), location: 0.6),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                    .frame(height: max(topInset + 56, 100))
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                }
            }
            .onChange(of: searching) { _, isSearching in
                // Opening the search carries the page up to it, so the field lands cleanly under
                // the top navigation bar with the tracks beneath it and no top-edge clipping.
                guard isSearching else { return }
                searchFocused = true
                if isLandscape {
                    withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo("search", anchor: .top) }
                } else {
                    let viewport = size.height + topInset
                    let searchRowHeight: CGFloat = 68 // top padding (12) + field (46) + bottom padding (10)
                    let desiredMinY = topInset + 10
                    let travel = max(viewport - searchRowHeight, 1)
                    let anchor = UnitPoint(x: 0.5, y: min(0.5, desiredMinY / travel))
                    Task { @MainActor in
                        await Task.yield()
                        guard searching, !isLandscape else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo("search", anchor: anchor) }
                    }
                }
            }
            .onChange(of: pendingScrollRowId) { _, targetId in
                guard let targetId else { return }
                Task { @MainActor in
                    // The full list re-lays out after the search closes; scroll once it exists, then
                    // again after the lazy rows settle so the landing spot is the real position.
                    try? await Task.sleep(for: .milliseconds(180))
                    withAnimation(.easeInOut(duration: 0.35)) {
                        reader.scrollTo(targetId, anchor: .center)
                    }
                    try? await Task.sleep(for: .milliseconds(420))
                    reader.scrollTo(targetId, anchor: .center)
                    if pendingScrollRowId == targetId { pendingScrollRowId = nil }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func landscapeArtwork(page: DetailPage, palette: ArtworkPalette, side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let customCover: UIImage? = page.type == .playlist ? CustomPlaylistCoverStore.shared.image(for: browseId) : nil
        let seasonalPoster: SeasonalPosterDescriptor? = (page.type == .playlist && customCover == nil)
            ? SeasonalPlaylistStore.shared.posterDescriptor(for: browseId)
            : nil
        return ZStack {
            if let customCover {
                Image(uiImage: customCover)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
                    .background(palette.elevatedColor)
            } else if let seasonalPoster {
                SeasonalEditorialPosterView(descriptor: seasonalPoster, cornerRadius: 14, isHeader: false)
                    .frame(width: side, height: side)
            } else {
                ArtworkImage(page.thumbnailUrl, pixels: ArtworkSize.header, cornerRadius: 14, preserveAspectRatio: page.type == .album)
                    .frame(width: side, height: side)
                    .background(page.type == .album ? Color.clear : palette.elevatedColor)
                if let canvas {
                    PlayerCanvasView(canvas: canvas, isPlaying: true)
                        .frame(width: side, height: side)
                        .accessibilityIdentifier("detail.canvas")
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay {
            if page.type != .album || customCover != nil || seasonalPoster != nil {
                shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            }
        }
        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
    }

    private func header(page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat, topInset: CGFloat,
                        isLandscape: Bool, songs: [Song], playtime: String?) -> some View {
        let display = headerDisplay(page: page, songs: songs, playtime: playtime)
        let customCover: UIImage? = page.type == .playlist ? CustomPlaylistCoverStore.shared.image(for: browseId) : nil
        let seasonalPoster: SeasonalPosterDescriptor? = (page.type == .playlist && customCover == nil)
            ? SeasonalPlaylistStore.shared.posterDescriptor(for: browseId)
            : nil
        return ZStack(alignment: .bottom) {
            DetailArtworkHeaderBackground(artwork: page.thumbnailUrl, palette: palette, artHeight: artHeight,
                                          reduceBlur: settings.reduceDynamicBlur,
                                          canvas: (customCover == nil && seasonalPoster == nil) ? canvas : nil,
                                          customImage: customCover,
                                          seasonalPoster: seasonalPoster,
                                          isAlbum: page.type == .album,
                                          topInset: topInset)
            VStack(spacing: 0) {
                Text(page.title)
                    .font(CollectionsType.headline)
                    .foregroundStyle(palette.onBackgroundColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.title")
                if !display.credit.isEmpty {
                    creditLine(display.credit, artist: display.tappableArtist, palette: palette)
                        .padding(.top, 2)
                }
                if !display.meta.isEmpty {
                    Text(display.meta)
                        .font(CollectionsType.labelSmall)
                        .tracking(0.7)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                        .padding(.top, 5)
                }
                if !songs.isEmpty {
                    actionRow(page: page, songs: songs)
                        .padding(.top, 14)
                }
            }
            .padding(.horizontal, CollectionsMetrics.headerGutter)
            .padding(.bottom, 14)
            // Hide header title/stats once the navigation bar takes over so translucent bars never
            // overlap the playlist title with the credit / track-count line beneath it.
            .opacity(bar.scrolled ? 0 : 1)
            .animation(.easeInOut(duration: 0.18), value: bar.scrolled)
        }
        // In `.named("detail")`, y = 0 sits right below the navigation bar; flip `bar.scrolled`
        // once the header's bottom clears that line so translucent bar titles never overlap stats.
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("detail")).maxY }) { maxY in
            guard !isLandscape, artHeight > 0 else { return }
            let now: Bool = maxY <= 24
            if now != bar.scrolled { withAnimation(.easeInOut(duration: 0.2)) { bar.scrolled = now } }
        }
    }

    /// Computes the header's subtitle line, metadata line, and optional tappable artist link.
    ///
    /// - Albums keep their artist credit tappable to open the artist page.
    /// - Playlists NEVER link to the first track's artist (plain non-tappable text) and format
    ///   their subtitle cleanly as `"{owner} {actualCount}首"` (avoiding YouTube's `"集"`).
    private func headerDisplay(page: DetailPage, songs: [Song], playtime: String?) -> (credit: String, meta: String, tappableArtist: Song?) {
        if page.type == .playlist {
            let creator = Self.playlistCreator(
                from: page.subtitle,
                fallbackAccountName: (store.playlistOwned[browseId] == true || browseId == "VLLM") ? model.accounts.account?.name : nil
            )
            let credit: String
            if !songs.isEmpty {
                let countText = LanguageBundle.isTraditionalChinese ? "\(songs.count)首" : L10n.trackCountPlural(songs.count)
                credit = creator.isEmpty ? countText : "\(creator) \(countText)"
            } else if !creator.isEmpty {
                credit = creator
            } else {
                credit = ShelfLocalization.cardSubtitle(page.subtitle)
            }
            let meta = [L10n.playlist, playtime]
                .compactMap { $0 }
                .joined(separator: " • ")
                .uppercased(with: LanguageBundle.locale)
            return (credit, meta, nil)
        }
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: songs.count, playtime: playtime)
        let credit = lines.credit.isEmpty ? (songs.first?.artist ?? "") : lines.credit
        return (credit, lines.meta, songs.first)
    }

    private static func playlistCreator(from subtitle: String, fallbackAccountName: String?) -> String {
        let ignoredKinds: Set<String> = DetailText.kindWords.union([
            "播放清單", "自動播放清單", "auto playlist", "專輯", "單曲", "藝人", "歌手"
        ])
        let parts = subtitle
            .components(separatedBy: CharacterSet(charactersIn: "•·,，"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let kept = parts.filter { part in
            let lower = part.lowercased()
            if ignoredKinds.contains(lower) { return false }
            if ShelfLocalization.trackCountToken(part) != nil { return false }
            if part.count == 4 && part.allSatisfy(\.isNumber) { return false }
            return true
        }
        if !kept.isEmpty {
            return kept.joined(separator: " ")
        }
        return fallbackAccountName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    @ViewBuilder
    private func creditLine(_ credit: String, artist: Song?, palette: ArtworkPalette) -> some View {
        let text = Text(credit)
            .font(CollectionsType.title)
            .foregroundStyle(artist != nil ? palette.accentColor : palette.onBackgroundVariantColor)
            .lineLimit(1)
        if let artist, let id = artist.artistId, !id.isEmpty {
            Button {
                model.router.open(.artist(browseId: id, seed: BrowseItem(browseId: id, title: artist.artist, subtitle: L10n.artist,
                                                                          thumbnailUrl: nil, type: .artist)))
            } label: { text }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.credit")
        } else {
            text
                .accessibilityIdentifier("detail.credit")
        }
    }

    /// Every release action is a circle; five of them come down a size so the row stays inside the
    /// header's gutter.
    private func actionRow(page: DetailPage, songs: [Song], compact: Bool = false) -> some View {
        let library = store.service.isSignedIn ? page.library : nil
        let circles = (library == nil ? 0 : 1) + 3
        let full = circles >= 4
        let size: CGFloat = compact ? (full ? 38 : 42) : (full ? 46 : 50)
        return HStack(spacing: compact ? 6 : (full ? 8 : 10)) {
            if let library {
                // A tick, not a filled plus: the pair reads "not yet / done", which is the state.
                CircleIconButton(symbol: library.saved ? AppSymbol.check : AppSymbol.plus,
                                 label: library.saved ? L10n.removeFromLibrary : L10n.addToLibrary,
                                 size: size, haptic: library.saved ? .toggleOff : .toggleOn, identifier: "detail.library") {
                    Task { await store.toggleLibrary(browseId) }
                }
            }
            PlaylistShuffleButton(browseId: browseId, pageTitle: page.title, size: size) {
                player.shufflePlay(songs, source: source(page))
            }
            PlaylistPlayPauseButton(browseId: browseId, pageTitle: page.title, size: size) {
                player.play(songs, startAt: 0, source: source(page))
            }
            CircleIconButton(symbol: searching ? AppSymbol.close : AppSymbol.search,
                             label: searching ? L10n.closeSearch : L10n.searchThisList, size: size, identifier: "detail.search") {
                if searching { closeSearch() } else { openSearch() }
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("detail")) }) {
                searchFieldFrame.toggleButtonRect = $0
            }
            CircleIconButton(symbol: AppSymbol.more, label: L10n.more, size: size, identifier: "detail.more") {
                openPageMenu(page: page, songs: songs)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private struct StableTrackRow: Identifiable {
        let id: String
        let scrollId: String
        let position: Int
        let song: Song
    }

    private static func buildStableRows(from queue: [Song]) -> [StableTrackRow] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(queue.count)
        return queue.enumerated().map { position, song in
            let scrollId: String = {
                if let setId = song.setVideoId, !setId.isEmpty { return "row:set:\(setId)" }
                return "row:vid:\(song.videoId)"
            }()
            let occurrence = counts[scrollId, default: 0]
            counts[scrollId] = occurrence + 1
            let uniqueId = occurrence == 0 ? scrollId : "\(scrollId)#\(occurrence)"
            return StableTrackRow(id: uniqueId, scrollId: scrollId, position: position, song: song)
        }
    }

    @ViewBuilder
    private func trackRows(page: DetailPage, palette: ArtworkPalette, queue: [Song], allSorted: [Song], numbers: [String: Int],
                           downloadedTint: Color?) -> some View {
        switch page.songs {
        case .loading:
            ForEach(0..<8, id: \.self) { _ in SongRowSkeleton() }
        case .error(let message):
            MessageState(message: message, textColor: palette.onBackgroundVariantColor)
        case .success(let all):
            // Every row on an album carries the same sleeve, so an album numbers its rows instead.
            let numbered = page.type == .album
            let isFilteredSearch: Bool = searching && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let rows = stableRowsMemo.value(for: queue, Self.buildStableRows)
            if rows.isEmpty && !all.isEmpty {
                MessageState(message: L10n.nothingMatches(query), textColor: palette.onBackgroundVariantColor)
            }
            ForEach(rows) { entry in
                let position = entry.position
                let song = entry.song
                let rowId: String = entry.scrollId
                let isHighlighted: Bool = highlightedRowId == rowId
                CollectionsSongRow(
                    song: numbered ? song : song.withFallbackArtwork(page.thumbnailUrl),
                    // The track's place on the release, not in what a filter or sort left.
                    trackNumber: numbered ? numbers[song.videoId] : nil,
                    subtitleColor: palette.onBackgroundVariantColor,
                    titleColor: palette.onBackgroundColor,
                    downloadedTint: downloadedTint,
                    activeTint: palette.accentColor
                ) {
                    if isFilteredSearch {
                        let fullIndex: Int = fullPlaylistIndex(of: song, in: allSorted) ?? position
                        let targetList: [Song] = allSorted.indices.contains(fullIndex) ? allSorted : queue
                        player.play(targetList, startAt: fullIndex, source: source(page))
                        closeSearch()
                        focusAndScroll(to: song)
                    } else {
                        player.play(queue, startAt: position, source: source(page))
                    }
                } onMore: {
                    openSongMenu(song, page: page)
                }
                .background(isHighlighted ? palette.accentColor.opacity(0.28) : Color.clear)
                .animation(.easeInOut(duration: 0.35), value: isHighlighted)
                .id(rowId)
                // An album's rows are numbered and draw no cover.
                .prefetchingCovers(after: position, in: numbered ? [] : queue) {
                    [$0.withFallbackArtwork(page.thumbnailUrl).thumbnailUrl]
                }
                if position < rows.count - 1 { RowDivider(color: palette.dividerColor) }
            }
        }
    }

    private func rowScrollId(for song: Song) -> String {
        if let setId = song.setVideoId, !setId.isEmpty { return "row:set:\(setId)" }
        return "row:vid:\(song.videoId)"
    }

    private func fullPlaylistIndex(of song: Song, in list: [Song]) -> Int? {
        if let setId = song.setVideoId, !setId.isEmpty,
           let matched = list.firstIndex(where: { $0.setVideoId == setId }) {
            return matched
        }
        return list.firstIndex(where: { $0.videoId == song.videoId })
    }

    private func focusAndScroll(to song: Song) {
        let targetId: String = rowScrollId(for: song)
        pendingScrollRowId = targetId
        highlightedRowId = targetId
        highlightClearTask?.cancel()
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_800))
            guard !Task.isCancelled else { return }
            if highlightedRowId == targetId {
                withAnimation(.easeOut(duration: 0.4)) { highlightedRowId = nil }
            }
        }
    }

    private func handleReorderFocusRequest(_ request: CollectionsStore.ReorderFocusRequest?) {
        guard let request, request.browseId == browseId else { return }
        store.pendingReorderFocus = nil
        settings.setDetailSongSort(.default, for: browseId)
        if searching || !query.isEmpty {
            closeSearch()
        }
        focusAndScroll(to: request.song)
        reorderFocusSong = request.song
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            showingReorderSheet = true
        }
    }

    // MARK: - More from Artist (Album Page)

    private struct OtherAlbumsQuery: Equatable {
        let type: BrowseType
        let browseId: String
        let artistId: String?
        let artistName: String
    }

    private func primaryArtistId(of page: DetailPage) -> String? {
        page.songs.value?.first(where: { !($0.artistId?.isEmpty ?? true) })?.artistId
    }

    private func moreFromArtistSection(artistName: String, items: [ShelfItem], palette: ArtworkPalette) -> some View {
        let cleanedArtist = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading: String
        if cleanedArtist.isEmpty {
            heading = LanguageBundle.isTraditionalChinese ? "其他專輯" : "More Albums"
        } else {
            heading = LanguageBundle.isTraditionalChinese ? "更多來自 \(cleanedArtist)" : "More from \(cleanedArtist)"
        }
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: heading, palette: palette)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        AlbumOtherReleaseCard(item: item, palette: palette)
                            .onTapGesture {
                                guard let route = ArtistScreen.route(for: item) else { return }
                                model.router.open(route)
                            }
                            .onLongPressGesture(minimumDuration: 0.4) {
                                guard let browse = item.asBrowseItem(), browse.type != .artist else { return }
                                Haptics.shared.play(.tap)
                                model.router.present(.browseActions(browse))
                            }
                            .prefetchingCovers(after: index, in: items, ahead: 6, pixels: ArtworkSize.card) { [$0.thumbnailUrl] }
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .accessibilityIdentifier("album.moreFromArtist")
    }

    // MARK: - Canvas

    private struct CanvasQuery: Equatable {
        let type: BrowseType
        let title: String
        let credit: String
        let enabled: Bool
        let spotifyFirst: Bool
    }

    /// The animated-canvas switch, with the player's Wi-Fi-only rule (Settings' "over cellular"
    /// switch) — a looping clip re-fetched on every loop is the same data cost on either page.
    private var canvasAllowed: Bool {
        CanvasPolicy.isAllowed(animatedCanvas: settings.animatedCanvas, canvasOverCellular: settings.canvasOverCellular,
                               network: model.network.status)
    }

    /// The credit line as the header shows it: the card's, or failing that the tracks' own artist.
    private func credit(of page: DetailPage) -> String {
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: page.songs.value?.count ?? 0)
        return lines.credit.isEmpty ? (page.songs.value?.first?.artist ?? "") : lines.credit
    }

    /// Animated cover art on the header, as the player has (DetailScreen.kt): albums only — a
    /// playlist's artwork is a collage, and nobody publishes a clip for one. Runs again when the
    /// credit fills in with the tracks, keeping a clip already playing if that pass finds nothing.
    private func loadCanvas(page: DetailPage) async {
        guard canvasAllowed, page.type == .album else {
            canvas = nil
            return
        }
        let credit = credit(of: page)
        // Nothing to search by until the header or the tracks have said whose album this is.
        guard !page.title.isEmpty, !credit.isEmpty else { return }
        let found = await store.service.albumCanvas(page.title, artist: credit, spotifyFirst: settings.prioritizeSpotifyCanvas)
        if let found { canvas = found }
    }

    // MARK: - Actions

    private func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    /// The search row's fade + slide, shared by opening, closing and the outside-tap dismissal.
    private static let searchMotion: Animation = .smooth(duration: 0.3)

    private func openSearch() {
        withAnimation(Self.searchMotion) { searching = true }
    }

    private func dismissKeyboard() {
        searchFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func closeSearch() {
        // Focus goes first so the keyboard starts its own slide down together with the row's exit.
        dismissKeyboard()
        withAnimation(Self.searchMotion) {
            searching = false
            query = ""
        }
    }

    /// A tap anywhere outside the field (and its toggle button) puts the keyboard away; with
    /// nothing typed it also closes the search row.
    private func handleOutsideSearchTap(at location: CGPoint) {
        guard searching else { return }
        let field = searchFieldFrame.rect
        if !field.isEmpty, field.insetBy(dx: -4, dy: -4).contains(location) { return }
        // Let the header/sidebar search toggle button own its own tap without double-toggling.
        let toggleButton = searchFieldFrame.toggleButtonRect
        if !toggleButton.isEmpty, toggleButton.insetBy(dx: -4, dy: -4).contains(location) { return }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            closeSearch()
        } else {
            dismissKeyboard()
        }
    }

    /// An album page's rows carry no album name of their own, so the page title is stamped on as
    /// they leave for the track menu or the download queue (MainActivity's `withAlbum`).
    private func withAlbum(_ song: Song, page: DetailPage) -> Song {
        guard page.type == .album, song.albumName == nil else { return song }
        var copy = song
        copy.albumName = page.title
        return copy
    }

    private func openSongMenu(_ song: Song, page: DetailPage) {
        model.router.present(.songActions(withAlbum(song, page: page)))
    }

    private func openPageMenu(page: DetailPage, songs: [Song]) {
        store.pageMenuContext = (browseId, songs.map { withAlbum($0, page: page) })
        model.router.present(.browseActions(BrowseItem(browseId: browseId, title: page.title, subtitle: page.subtitle,
                                                       thumbnailUrl: page.thumbnailUrl, type: page.type)))
    }
}

/// Whether an album or playlist page has scrolled its header under the bar.
@MainActor
@Observable
final class DetailBarState {
    var scrolled = false
}

/// Plain (unobserved) storage for the detail search field and toggle button frames.
final class SearchFieldFrameBox {
    var rect: CGRect = .zero
    var toggleButtonRect: CGRect = .zero
}

/// The bar's title and background, which come in once the header's own title has gone under it
/// (MainActivity's `detailScrolled`). A modifier of its own so the flag is read here alone: the
/// page's body, and the track list it builds, stay put as the flag flips.
private struct DetailBar: ViewModifier {
    let state: DetailBarState
    let title: String
    /// The list search is open: rows scroll under the bar, so it carries its material regardless
    /// of whether the header has gone under it yet.
    var searching: Bool = false

    func body(content: Content) -> some View {
        content
            .navigationTitle(state.scrolled ? title : "")
            .toolbarBackground(state.scrolled || searching ? .visible : .hidden, for: .navigationBar)
    }
}

/// The filter box under the header while the search circle is lit (DetailScreen.kt's
/// DetailSearchField): live rather than submit-on-enter, since the list is already in memory. Its
/// ✕ clears the text, or closes the search when there is nothing to clear.
struct DetailSearchField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let palette: ArtworkPalette
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AppSymbol.search)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.onBackgroundVariantColor)
            TextField(L10n.searchThisList, text: $query)
                .font(CollectionsType.body)
                .foregroundStyle(palette.onBackgroundColor)
                .tint(palette.accentColor)
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("detail.searchField")
            Button {
                if query.isEmpty { onClose() } else { query = "" }
            } label: {
                Image(systemName: AppSymbol.close)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(query.isEmpty ? L10n.closeSearch : L10n.clearSearch)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.bottom, 10)
    }
}

/// Horizontal card for "More from [Artist]" on an album detail page, matching the Home
/// "Albums & Singles" square rounded card styling with up to 2 title lines and release year.
private struct AlbumOtherReleaseCard: View {
    let item: ShelfItem
    let palette: ArtworkPalette

    private static let cardWidth: CGFloat = 148

    private var yearOrSubtitle: String {
        let raw = item.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        let parts = raw
            .components(separatedBy: CharacterSet(charactersIn: "•·,，/ "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let year = parts.first(where: { $0.count == 4 && $0.allSatisfy(\.isNumber) && ($0.hasPrefix("19") || $0.hasPrefix("20")) }) {
            return year
        }
        return ShelfLocalization.cardSubtitle(raw)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(width: Self.cardWidth, height: Self.cardWidth)
                .overlay {
                    ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 12)
                }
                .background(palette.elevatedColor, in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
            Text(item.title)
                .font(CollectionsType.title)
                .foregroundStyle(palette.onBackgroundColor)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .padding(.top, 8)
            let meta = yearOrSubtitle
            if !meta.isEmpty {
                Text(meta)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
        }
        .frame(width: Self.cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("album.otherReleaseCard")
    }
}

extension Song {
    /// A playlist row with no cover of its own borrows the page's.
    func withFallbackArtwork(_ fallback: String?) -> Song {
        guard thumbnailUrl == nil, let fallback else { return self }
        var copy = self
        copy.thumbnailUrl = fallback
        return copy
    }
}
