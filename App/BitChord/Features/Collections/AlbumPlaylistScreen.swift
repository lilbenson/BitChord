import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// An album or playlist page (ports ui/screens/DetailScreen.kt's release half, placed the way
/// MainActivity.kt places it).
///
/// The sleeve is framed on a single flat artwork background color cleanly below the navigation
/// bar (keeping full-bleed heroes strictly for Artist pages). Under the sleeve: title, credit,
/// metadata line, and `[Shuffle | Play | + Library]` across one bar, while Search, Sort, and More
/// live in the trailing navigation bar without the profile photo.
struct AlbumPlaylistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var opened = false
    @State private var loadedListener: String?
    @State private var query = ""
    /// Whether the header has gone under the bar, read only by ``DetailBar``: it flips mid-scroll,
    /// and read here it would rebuild the whole track list each time it did.
    @State private var bar = DetailBarState()
    @State private var trackList = ViewMemo<DetailTrackList.Input, DetailTrackList>()
    /// The album's looping clip over the sleeve, when its label published one.
    @State private var canvas: CanvasArtwork?
    @FocusState private var searchFocused: Bool
    @State private var showingAddSongs = false

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var searching: Bool { model.router.detailSearchingBrowseId == browseId }
    private var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }

    private var page: DetailPage {
        store.page(browseId) ?? DetailPage(
            browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
            thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: type
        )
    }

    private var type: BrowseType { BrowseType.of(browseId: browseId, fallback: seed?.type ?? .playlist) }

    var body: some View {
        let page = page
        ArtworkPaletteReader(artwork: page.thumbnailUrl) { palette in
            ZStack {
                ReleaseBlurBackdrop(artwork: page.thumbnailUrl, palette: palette, reduceBlur: settings.reduceDynamicBlur)
                    .ignoresSafeArea()
                GeometryReader { proxy in
                    content(page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top,
                            bottomInset: proxy.safeAreaInsets.bottom)
                        .overlay(alignment: .top) {
                            DetailTopBarFadeScrim(bar: bar, palette: palette, topInset: proxy.safeAreaInsets.top)
                        }
                }
                // Named outside the scroll view: named on it, the space scrolls with the content and the
                // header's reading never moves.
                .coordinateSpace(name: "detail")
            }
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .modifier(DetailBar(state: bar, title: page.title, showsSystemBackground: false))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            if model.router.detailSearchingBrowseId == browseId {
                model.router.detailSearchingBrowseId = nil
            }
        }
        .task(id: store.service.listenerKey) {
            let listener = store.service.listenerKey
            let needsLoad = !opened
                || loadedListener != listener
                || store.page(browseId) == nil
                || (store.page(browseId)?.songs.isLoading == true && !store.isPageLoading(browseId))
            guard needsLoad else { return }
            opened = true
            loadedListener = listener
            await Task { await store.openPage(browseId, seed: seed, type: type) }.value
        }
        .task(id: CanvasQuery(type: page.type, title: page.title, credit: credit(of: page), enabled: canvasAllowed,
                              spotifyFirst: settings.prioritizeSpotifyCanvas)) {
            await loadCanvas(page: page)
        }
        .sheet(isPresented: $showingAddSongs) {
            AddSongsSheet(
                item: BrowseItem(browseId: browseId, title: page.title, subtitle: page.subtitle,
                                 thumbnailUrl: page.thumbnailUrl, type: page.type),
                ownedPlaylist: store.editablePlaylist(browseId),
                suggested: page.suggestedSongs,
                existingVideoIds: Set((page.songs.value ?? []).map(\.videoId))
            )
        }
        .task(id: browseId) {
            // An owned playlist's + adds songs instead of saving to the library, so ownership
            // has to be known before the header's action row settles.
            guard type == .playlist, store.service.isSignedIn else { return }
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(browseId)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.detail")
    }

    // MARK: - Content

    @ViewBuilder
    private func content(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat, bottomInset: CGFloat) -> some View {
        let sleeveSize = framedSleeveSize(for: size)
        let tracks = trackList.value(for: DetailTrackList.Input(songs: page.songs.value ?? [], suggested: page.suggestedSongs,
                                                                sort: settings.detailSongSort(for: browseId), query: query),
                                     DetailTrackList.init)
        let suggested = tracks.suggested
        // Every row qualifies on a page that is itself a reading of this device, where the badge
        // would say nothing.
        let downloadedTint: Color? = LocalBrowseID.isLocal(browseId) ? nil : palette.accentColor

        ScrollViewReader { reader in
            ScrollView {
                // The header sits outside the lazy stack: it reports how far the page has scrolled,
                // and a lazy stack drops it once it is out of sight — which put the bar's title
                // back to hidden just as the header's own title had gone under it.
                VStack(spacing: 0) {
                    header(page: page, palette: palette, sleeveSize: sleeveSize, topInset: topInset, songs: tracks.sorted, playtime: tracks.playtime)
                        .id("header")
                        .zIndex(1)
                    if searching {
                        DetailSearchField(query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch)
                            .id("search")
                            .transition(
                                .asymmetric(
                                    insertion: .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.96, anchor: .top)),
                                    removal: .opacity.combined(with: .move(edge: .top))
                                )
                            )
                    }
                    LazyVStack(spacing: 0) {
                        if page.type == .album, let description = page.description, !description.isEmpty {
                            AboutSection(title: L10n.aboutAlbum, text: description, palette: palette)
                                .padding(.bottom, 12)
                        }
                        trackRows(page: page, palette: palette, queue: tracks.rows, numbers: tracks.numbers, downloadedTint: downloadedTint)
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
                    }
                }
                .clipped()
                .animation(reduceMotion ? .linear(duration: 0.14) : .spring(response: 0.34, dampingFraction: 0.86), value: searching)
                .padding(.bottom, detailBottomInset(bottomInset: bottomInset, isPlaying: player.currentSong != nil))
            }
            .ignoresSafeArea(edges: .top)
            .detailHideTopScrollEdge()
            .scrollDismissesKeyboard(.interactively)
            .task(id: searching) {
                guard searching else {
                    searchFocused = false
                    if !query.isEmpty { query = "" }
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(45))
                } catch {
                    return
                }
                guard !Task.isCancelled, searching else { return }
                let viewport = size.height + topInset + bottomInset
                let topClearance = topInset + 58
                let fraction = viewport > 56 ? min(0.45, max(0, topClearance / (viewport - 56))) : 0
                withAnimation(reduceMotion ? .linear(duration: 0.12) : .easeInOut(duration: 0.28)) {
                    reader.scrollTo("search", anchor: UnitPoint(x: 0.5, y: fraction))
                }
                do {
                    try await Task.sleep(for: .milliseconds(160))
                } catch {
                    return
                }
                guard !Task.isCancelled, searching else { return }
                searchFocused = true
            }
        }
    }

    private func framedSleeveSize(for size: CGSize) -> CGFloat {
        let widthCap = size.width * 0.76
        let heightCap = size.height * 0.46
        return max(140, min(widthCap, min(heightCap, 380)))
    }

    private func header(page: DetailPage, palette: ArtworkPalette, sleeveSize: CGFloat, topInset: CGFloat, songs: [Song], playtime: String?) -> some View {
        let lines = DetailText.headerLines(subtitle: page.subtitle, type: page.type, trackCount: songs.count,
                                           playtime: playtime)
        // A browse card's subtitle sometimes omits the artist; the tracks know who it is.
        let credit = lines.credit.isEmpty ? (songs.first?.artist ?? "") : lines.credit
        let artist = songs.first
        let sleeveShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 0) {
            Color.clear
                .frame(width: sleeveSize, height: sleeveSize)
                .overlay {
                    ArtworkImage(page.thumbnailUrl, pixels: ArtworkSize.header, cornerRadius: 0)
                        .scaledToFill()
                        .frame(width: sleeveSize, height: sleeveSize)
                }
                .overlay {
                    if let canvas {
                        PlayerCanvasView(canvas: canvas, isPlaying: true)
                            .accessibilityIdentifier("detail.canvas")
                    }
                }
                .background(palette.elevatedColor)
                .clipShape(sleeveShape)
                .overlay(sleeveShape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.65))
                .shadow(color: .black.opacity(0.38), radius: 18, y: 10)
                .padding(.top, topInset + 56)

            VStack(spacing: 0) {
                Text(page.title)
                    .font(CollectionsType.headline)
                    .foregroundStyle(palette.onBackgroundColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.title")
                if !credit.isEmpty {
                    creditLine(credit, artist: artist, palette: palette)
                        .padding(.top, 2)
                }
                if !lines.meta.isEmpty {
                    Text(lines.meta)
                        .font(CollectionsType.labelSmall)
                        .tracking(0.7)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                        .padding(.top, 5)
                }
                if !songs.isEmpty {
                    actionRow(page: page, songs: songs)
                        .padding(.top, 18)
                }
            }
            .padding(.top, 20)
            .padding(.horizontal, CollectionsMetrics.headerGutter)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        // Hysteresis prevents rapid toggling at the scroll threshold (e.g. during search scroll).
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named("detail")).minY }) { minY in
            guard sleeveSize > 0 else { return }
            let scrolledOffset = -minY
            if !bar.scrolled, scrolledOffset > sleeveSize + 28 {
                bar.scrolled = true
            } else if bar.scrolled, scrolledOffset < sleeveSize + 10 {
                bar.scrolled = false
            }
        }
    }

    @ViewBuilder
    private func creditLine(_ credit: String, artist: Song?, palette: ArtworkPalette) -> some View {
        let text = Text(credit)
            .font(CollectionsType.body)
            .foregroundStyle(palette.onBackgroundVariantColor)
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
        }
    }

    /// Release bar matching Android (`DetailScreen.kt`): `[Shuffle (50pt) | Wide White ▶ Play | + Library (50pt)]`,
    /// or `[Wide White ▶ Play | Glass Shuffle]` when the release is already local on-device.
    private func actionRow(page: DetailPage, songs: [Song]) -> some View {
        let library = store.service.isSignedIn ? page.library : nil
        let isLocal = LocalBrowseID.isLocal(browseId)
        return HStack(spacing: 14) {
            if isLocal {
                PlayPill(expanded: true, size: 50) {
                    player.play(songs, startAt: 0, source: source(page))
                }
                DetailSecondaryPill(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: 50, identifier: "detail.shuffle") {
                    player.shufflePlay(songs, source: source(page))
                }
            } else {
                CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: 50, haptic: .resume, identifier: "detail.shuffle") {
                    player.shufflePlay(songs, source: source(page))
                }
                PlayPill(expanded: true, size: 50) {
                    player.play(songs, startAt: 0, source: source(page))
                }
                if store.editablePlaylist(browseId) != nil {
                    // The account's own playlist has no library toggle (YouTube sends none, which
                    // left this + greyed out and dead): it adds songs, as Edit's + does.
                    CircleIconButton(
                        symbol: AppSymbol.plus,
                        label: L10n.addToPlaylist,
                        size: 50,
                        haptic: .toggleOn,
                        identifier: "detail.addSongs"
                    ) {
                        showingAddSongs = true
                    }
                } else {
                    CircleIconButton(
                        symbol: library?.saved == true ? AppSymbol.check : AppSymbol.plus,
                        label: library?.saved == true ? L10n.removeFromLibrary : L10n.addToLibrary,
                        size: 50,
                        haptic: library?.saved == true ? .toggleOff : .toggleOn,
                        enabled: library != nil,
                        identifier: "detail.library"
                    ) {
                        Task { await store.toggleLibrary(browseId) }
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, CollectionsMetrics.headerGutter)
    }

    @ViewBuilder
    private func trackRows(page: DetailPage, palette: ArtworkPalette, queue: [Song], numbers: [String: Int],
                           downloadedTint: Color?) -> some View {
        switch page.songs {
        case .loading:
            ForEach(0..<8, id: \.self) { _ in SongRowSkeleton() }
        case .error(let message):
            MessageState(message: message, textColor: palette.onBackgroundVariantColor)
        case .success(let all):
            // Every row on an album carries the same sleeve, so an album numbers its rows instead.
            let numbered = page.type == .album
            if queue.isEmpty && !all.isEmpty {
                MessageState(message: L10n.nothingMatches(query), textColor: palette.onBackgroundVariantColor)
            }
            ForEach(IndexedSong.list(queue)) { entry in
                let song = entry.song
                CollectionsSongRow(
                    song: numbered ? song : song.withFallbackArtwork(page.thumbnailUrl),
                    // The track's place on the release, not in what a filter or sort left.
                    trackNumber: numbered ? numbers[song.videoId] : nil,
                    subtitleColor: palette.onBackgroundVariantColor,
                    titleColor: palette.onBackgroundColor,
                    downloadedTint: downloadedTint,
                    activeTint: palette.accentColor
                ) {
                    player.play(queue, startAt: entry.index, source: source(page))
                } onMore: {
                    openSongMenu(song, page: page)
                }
                // An album's rows are numbered and draw no cover.
                .prefetchingCovers(after: entry.index, in: numbered ? [] : queue) {
                    [$0.withFallbackArtwork(page.thumbnailUrl).thumbnailUrl]
                }
                if entry.index < queue.count - 1 { RowDivider(color: palette.dividerColor) }
            }
        }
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

    private func closeSearch() {
        searchFocused = false
        withAnimation(reduceMotion ? .linear(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.88)) {
            model.router.detailSearchingBrowseId = nil
            query = ""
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
        let prepared = withAlbum(song, page: page).withFallbackArtwork(page.thumbnailUrl)
        model.router.present(.songActions(prepared))
    }
}

/// Whether an album or playlist page has scrolled its header under the bar.
@MainActor
@Observable
final class DetailBarState {
    var scrolled = false
}

/// The bar's title and fade chrome without toggling UIKit's `toolbarBackground` on release
/// pages (which causes a jarring bar snap during scroll and inline-search transitions). Compact
/// widths crossfade `.principal` smoothly; regular widths (iPad) leave the center clear for the tab pill.
struct DetailBar: ViewModifier {
    let state: DetailBarState
    let title: String
    var showsSystemBackground: Bool = true
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        if showsSystemBackground {
            content
                .navigationTitle(state.scrolled ? title : "")
                .toolbarBackground(state.scrolled ? .visible : .hidden, for: .navigationBar)
        } else {
            content
                .navigationTitle(sizeClass == .compact ? "" : (state.scrolled ? title : ""))
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar {
                    if sizeClass == .compact {
                        ToolbarItem(placement: .principal) {
                            Text(title)
                                .font(.headline)
                                .lineLimit(1)
                                .opacity(state.scrolled ? 1 : 0)
                                .animation(.easeInOut(duration: 0.22), value: state.scrolled)
                        }
                    }
                }
        }
    }
}

/// Soft top-edge fade under the transparent navigation bar once scrolled past the sleeve.
private struct DetailTopBarFadeScrim: View {
    let bar: DetailBarState
    let palette: ArtworkPalette
    let topInset: CGFloat

    var body: some View {
        let dark = palette.background.luminance < 0.5
        let edgeColor = dark ? Color(red: 0.04, green: 0.04, blue: 0.05) : palette.backgroundColor
        LinearGradient(
            stops: [
                .init(color: edgeColor.opacity(0.55), location: 0),
                .init(color: edgeColor.opacity(0.28), location: 0.62),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: topInset + 58)
        .ignoresSafeArea(edges: .top)
        .opacity(bar.scrolled ? 1 : 0)
        .animation(.easeInOut(duration: 0.22), value: bar.scrolled)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
        .background(palette.elevatedColor.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.bottom, 10)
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

private extension View {
    @ViewBuilder
    func detailHideTopScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}
