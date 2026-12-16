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
    @State private var opened = false
    @State private var searching = false
    @State private var query = ""
    /// Whether the header has gone under the bar, read only by ``DetailBar``: it flips mid-scroll,
    /// and read here it would rebuild the whole track list each time it did.
    @State private var bar = DetailBarState()
    @State private var trackList = ViewMemo<DetailTrackList.Input, DetailTrackList>()
    /// The album's looping clip over the sleeve, when its label published one.
    @State private var canvas: CanvasArtwork?
    @State private var highlightedRowId: String?
    @State private var pendingScrollRowId: String?
    @State private var highlightClearTask: Task<Void, Never>?
    @State private var showingReorderSheet = false
    @State private var reorderFocusSong: Song?
    @State private var scrollState = PlaylistScrollState()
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
            .background(ArtworkWash(palette: palette))
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .modifier(DetailBar(state: bar, title: page.title, searching: searching))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !opened else { return }
            opened = true
            // Keep already-loaded tracks intact across orientation changes instead of re-fetching.
            if store.page(browseId)?.songs.value != nil { return }
            await store.openPage(browseId, seed: seed, type: type)
        }
        .task(id: CanvasQuery(type: page.type, title: page.title, credit: credit(of: page), enabled: canvasAllowed,
                              spotifyFirst: settings.prioritizeSpotifyCanvas)) {
            await loadCanvas(page: page)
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

        if isLandscape {
            landscapeContent(page: page, palette: palette, size: size, bottomInset: bottomInset,
                             tracks: tracks, suggested: suggested, downloadedTint: downloadedTint)
        } else {
            portraitContent(page: page, palette: palette, size: size, topInset: topInset, bottomInset: bottomInset,
                            tracks: tracks, suggested: suggested, downloadedTint: downloadedTint)
        }
    }

    @ViewBuilder
    private func portraitContent(page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat, bottomInset: CGFloat,
                                 tracks: DetailTrackList, suggested: [Song], downloadedTint: Color?) -> some View {
        let artHeight = detailArtHeight(size: size, isArtist: false)

        ScrollViewReader { reader in
            let showFastScrollbar = tracks.rows.count >= 10
            let listBottomInset = detailBottomInset(bottomInset: bottomInset, isPlaying: player.currentSong != nil)
            ScrollView {
                // The header sits outside the lazy stack: it reports how far the page has scrolled,
                // and a lazy stack drops it once it is out of sight — which put the bar's title
                // back to hidden just as the header's own title had gone under it.
                VStack(spacing: 0) {
                header(page: page, palette: palette, artHeight: artHeight, topInset: topInset, songs: tracks.sorted, playtime: tracks.playtime)
                    .id("header")
                LazyVStack(spacing: 0) {
                    if searching {
                        DetailSearchField(query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch)
                            .padding(.top, 8)
                            .id("search")
                    }
                    if page.type == .album, let description = page.description, !description.isEmpty {
                        AboutSection(title: L10n.aboutAlbum, text: description, palette: palette)
                            .padding(.bottom, 12)
                    }
                    trackRows(page: page, palette: palette, queue: tracks.rows, allSorted: tracks.sorted, numbers: tracks.numbers, downloadedTint: downloadedTint)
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
                .padding(.bottom, listBottomInset)
            }
            .scrollIndicators(showFastScrollbar ? .hidden : .automatic)
            .trackPlaylistScrollProgress(scrollState, trackStartOffset: max(artHeight - topInset, 0))
            .ignoresSafeArea(edges: .top)
            // While the list is being searched the rows scroll up under the bar, so the bar gets
            // its material (DetailBar) and a soft edge instead of the artwork-friendly hidden one:
            // nothing slides visibly behind the back button, the title or the sort button.
            .topScrollEdge(hidden: !searching)
            .softBottomScrollEdge()
            .trackBottomChromeScroll()
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .top) {
                // Soft persistent top scrim while the translucent navigation bar sits over artwork
                // so the status bar time, battery, back and sort buttons remain legible on light covers.
                if !bar.scrolled {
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
            .overlay(alignment: .trailing) {
                if showFastScrollbar {
                    PlaylistFastScrollbar(
                        itemCount: tracks.rows.count,
                        state: scrollState,
                        tint: palette.onBackgroundColor,
                        accent: palette.accentColor
                    ) { targetIndex in
                        guard tracks.rows.indices.contains(targetIndex) else { return }
                        if targetIndex == 0 {
                            reader.scrollTo("header", anchor: .top)
                        } else {
                            let targetId = rowScrollId(for: tracks.rows[targetIndex])
                            reader.scrollTo(targetId, anchor: targetIndex == tracks.rows.count - 1 ? .bottom : .center)
                        }
                    }
                    .padding(.top, max(topInset, 12) + 8)
                    .padding(.bottom, max(listBottomInset, 24) + 8)
                }
            }
            .onChange(of: searching) { _, isSearching in
                // Opening the search carries the page up to it, so the field lands under the bar
                // with the tracks beneath it.
                guard isSearching else { return }
                searchFocused = true
                // The list runs up under the bar, so "top" would park the field beneath it: the
                // anchor is set just clear of the bar instead (Android scrolls to the item less the
                // top bar's padding).
                let viewport = size.height + topInset
                let anchor = UnitPoint(x: 0.5, y: viewport > 0 ? min(0.5, (topInset + 14) / viewport) : 0)
                withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo("search", anchor: anchor) }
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
    }

    /// Native iPadOS / macOS Apple Music split-column layout for landscape: a fixed left pane with
    /// the full 1:1 rounded artwork, title, metadata and circular actions (~36% width), beside a
    /// full-height independently scrollable track list on the right (~64% width).
    @ViewBuilder
    private func landscapeContent(page: DetailPage, palette: ArtworkPalette, size: CGSize, bottomInset: CGFloat,
                                  tracks: DetailTrackList, suggested: [Song], downloadedTint: Color?) -> some View {
        let compact = size.height < 480
        let leftWidth = min(max(size.width * 0.36, 220), 340)
        let maxArtFromHeight = max(110, size.height - (compact ? 148 : 196))
        let artSide = min(leftWidth - 28, maxArtFromHeight)
        let display = headerDisplay(page: page, songs: tracks.sorted, playtime: tracks.playtime)

        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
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

            Rectangle()
                .fill(palette.dividerColor.opacity(0.6))
                .frame(width: 0.5)
                .padding(.vertical, 12)

            ScrollViewReader { reader in
                let showFastScrollbar = tracks.rows.count >= 10
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if searching {
                            DetailSearchField(query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch)
                                .padding(.top, 8)
                                .id("search")
                        }
                        if page.type == .album, let description = page.description, !description.isEmpty {
                            AboutSection(title: L10n.aboutAlbum, text: description, palette: palette)
                                .padding(.top, 8)
                                .padding(.bottom, 12)
                        }
                        trackRows(page: page, palette: palette, queue: tracks.rows, allSorted: tracks.sorted, numbers: tracks.numbers, downloadedTint: downloadedTint)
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
                    .padding(.top, 4)
                    .padding(.bottom, max(20, bottomInset + 12))
                }
                .scrollIndicators(showFastScrollbar ? .hidden : .automatic)
                .trackPlaylistScrollProgress(scrollState)
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .top) {
                // Soft persistent top scrim while the translucent navigation bar sits over artwork
                // so the status bar time, battery, back and sort buttons remain legible on light covers.
                if !bar.scrolled {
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
            .overlay(alignment: .trailing) {
                    if showFastScrollbar {
                        PlaylistFastScrollbar(
                            itemCount: tracks.rows.count,
                            state: scrollState,
                            tint: palette.onBackgroundColor,
                            accent: palette.accentColor
                        ) { targetIndex in
                            guard tracks.rows.indices.contains(targetIndex) else { return }
                            let targetId = rowScrollId(for: tracks.rows[targetIndex])
                            reader.scrollTo(targetId, anchor: targetIndex == 0 ? .top : (targetIndex == tracks.rows.count - 1 ? .bottom : .center))
                        }
                        .padding(.top, 12)
                        .padding(.bottom, max(20, bottomInset + 12))
                    }
                }
                .onChange(of: searching) { _, isSearching in
                    guard isSearching else { return }
                    searchFocused = true
                    withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo("search", anchor: .top) }
                }
                .onChange(of: pendingScrollRowId) { _, targetId in
                    guard let targetId else { return }
                    Task { @MainActor in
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
        .onAppear {
            if bar.scrolled { bar.scrolled = false }
        }
    }

    private func landscapeArtwork(page: DetailPage, palette: ArtworkPalette, side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let customCover: UIImage? = page.type == .playlist ? CustomPlaylistCoverStore.shared.image(for: browseId) : nil
        return ZStack {
            if let customCover {
                Image(uiImage: customCover)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
                    .background(palette.elevatedColor)
            } else {
                ArtworkImage(page.thumbnailUrl, pixels: ArtworkSize.header, cornerRadius: 14)
                    .frame(width: side, height: side)
                    .background(palette.elevatedColor)
                if let canvas {
                    PlayerCanvasView(canvas: canvas, isPlaying: true)
                        .frame(width: side, height: side)
                        .accessibilityIdentifier("detail.canvas")
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
    }

    private func header(page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat, topInset: CGFloat, songs: [Song], playtime: String?) -> some View {
        let display = headerDisplay(page: page, songs: songs, playtime: playtime)
        let customCover: UIImage? = page.type == .playlist ? CustomPlaylistCoverStore.shared.image(for: browseId) : nil
        return ZStack(alignment: .bottom) {
            DetailArtworkHeaderBackground(artwork: page.thumbnailUrl, palette: palette, artHeight: artHeight,
                                          reduceBlur: settings.reduceDynamicBlur,
                                          canvas: customCover == nil ? canvas : nil,
                                          customImage: customCover,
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
            guard artHeight > 0 else { return }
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
            CircleIconButton(symbol: AppSymbol.shuffle, label: L10n.shuffle, size: size, haptic: .resume, identifier: "detail.shuffle") {
                player.shufflePlay(songs, source: source(page))
            }
            PlayPill(iconOnly: true, size: size) {
                player.play(songs, startAt: 0, source: source(page))
            }
            CircleIconButton(symbol: searching ? AppSymbol.close : AppSymbol.search,
                             label: searching ? L10n.closeSearch : L10n.searchThisList, size: size, identifier: "detail.search") {
                if searching { closeSearch() } else { searching = true }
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

    private func stableRows(from queue: [Song]) -> [StableTrackRow] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(queue.count)
        return queue.enumerated().map { position, song in
            let scrollId = rowScrollId(for: song)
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
            let rows = stableRows(from: queue)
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
        searching = false
        query = ""
        searchFocused = false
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

extension Song {
    /// A playlist row with no cover of its own borrows the page's.
    func withFallbackArtwork(_ fallback: String?) -> Song {
        guard thumbnailUrl == nil, let fallback else { return self }
        var copy = self
        copy.thumbnailUrl = fallback
        return copy
    }
}
