import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// Home (ports ui/screens/HomeScreen.kt and how MainActivity.kt places it on the Home tab).
///
/// Top to bottom, as on Android: the page title ("Listen Now", here a heading inside the scroll view),
/// the sign-in banner when signed out, then YouTube Music's shelves. "Recents" leads when signed
/// in, as a sideways row of four-track columns or big cards (toggled in its heading); otherwise the first
/// shelf is the big-card hero; every other shelf is a row of square cards. More shelves load as
/// the end nears, and pulling down refreshes in place.
///
/// Tapping a song card plays it as a one-off (MainActivity's `playRadio`: it plays, the listener's
/// queue follows, AutoPlay carries on); tapping any other card opens its page. Holding a card opens
/// the song or album/playlist menu (none for artists). There is no toolbar of its own: the shared
/// top bar is the only chrome.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var feed = HomeFeedModel()
    private var seasonalStore: SeasonalPlaylistStore { SeasonalPlaylistStore.shared }

    private var collectionsStore: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let state = feed.state
        GeometryReader { proxy in
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ScrollingTabHeading(title: L10n.listenNow).id("home.top")
                        if !model.accounts.isSignedIn {
                            SignInBanner { model.router.present(.googleSignIn) }
                                .padding(.bottom, 8)
                        }
                        // Each state gets a container of its own. The shell's version switched states
                        // inside one LazyVStack, skeletons as `ForEach(0..<4, id: \.self)` and shelves as
                        // `ForEach(…, id: \.offset)`: the same ids, so the lazy stack kept the skeleton
                        // rows it already had and Home stayed on its skeleton over a loaded feed.
                        switch state {
                        case .loading:
                            VStack(alignment: .leading, spacing: 0) {
                                if feed.recentlyPlayedLoading {
                                    RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: proxy.size.width)
                                    // Recents owns the leading layout while it loads, so the feed
                                    // behind it starts with ordinary shelves rather than a hero.
                                    FeedSkeleton(firstIsHero: false, width: proxy.size.width)
                                } else {
                                    FeedSkeleton(width: proxy.size.width)
                                }
                            }
                            .transition(.opacity)
                        case .error(let message):
                            BrowseMessage(message: message, actionTitle: L10n.retry) { reload() }
                            // The feed needs a connection; what's already on the device doesn't.
                            Button(DownloadsText.offlineBackup) { model.router.open(.offlineBackup) }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .frame(maxWidth: .infinity)
                                .accessibilityIdentifier("home.offlineBackup")
                        case .success(let shelves):
                            shelfList(shelves, width: proxy.size.width)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .softTopScrollEdge()
                .tabScrollBottomClearance()
                .refreshable {
                    async let feedRefresh: Void = feed.refresh(model.repository, listener: model.accounts.listenerKey, signedIn: model.accounts.isSignedIn)
                    async let seasonalRefresh: Void = seasonalStore.loadIfNeeded(repository: model.repository, force: true)
                    if model.accounts.isSignedIn {
                        await collectionsStore.refreshLibrary()
                        await collectionsStore.loadPlaylists()
                        await collectionsStore.loadHistory(force: true)
                    }
                    await feedRefresh
                    await seasonalRefresh
                    refreshPersonalization()
                }
                .onChange(of: model.router.scrollToTopTrigger[.home]) { _, _ in
                    withAnimation(.easeInOut(duration: 0.35)) {
                        scrollProxy.scrollTo("home.top", anchor: .top)
                    }
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            #if DEBUG
            if BrowseDebugLaunch.take("explore") != nil || BrowseDebugLaunch.target == "moodGenre" {
                model.router.select(.explore)
            } else if let query = BrowseDebugLaunch.take("search:") {
                model.router.select(.search)
                model.router.pendingSearch = AppRouter.PendingSearch(query: query, play: false)
            } else if BrowseDebugLaunch.target?.hasPrefix("typing:") == true {
                model.router.select(.search)
            } else if BrowseDebugLaunch.take("recents") != nil {
                for song in BrowseDebugLaunch.sampleRecents { model.searchHistory.record(SearchHistoryEntity(song: song)) }
                model.searchHistory.record(SearchHistoryEntity(item: BrowseItem(
                    browseId: "UC_kRDKYrUlrbtrSiyu5Tflg", title: "Daft Punk", subtitle: "", thumbnailUrl: nil, type: .artist)))
                model.router.select(.search)
            }
            #endif
        }
        .task(id: model.accounts.listenerKey) {
            Task { await seasonalStore.loadIfNeeded(repository: model.repository) }
            if model.accounts.isSignedIn {
                collectionsStore.restoreCachedHomePlaylistsIfNeeded()
                Task {
                    await collectionsStore.loadLibraryIfNeeded()
                    await collectionsStore.loadPlaylistsIfNeeded()
                    await collectionsStore.loadHistory()
                    refreshPersonalization()
                }
            }
            // A different listener (sign-in, profile switch, sign-out) gets their own feed.
            guard !feed.isLoaded(for: model.accounts.listenerKey) else {
                refreshPersonalization()
                return
            }
            reload()
        }
        .onChange(of: collectionsStore.library.value?.shelves.count) { _, _ in
            refreshPersonalization()
        }
        .onChange(of: collectionsStore.history.value?.count) { _, _ in
            refreshPersonalization()
        }
        .onChange(of: model.settings.preferMusicOnly) { _, preferAudio in
            Task { await seasonalStore.loadIfNeeded(repository: model.repository, preferMusicOnly: preferAudio, force: true) }
        }
        .onChange(of: feed.state.value?.count) { _, _ in
            refreshPersonalization()
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.home")
    }

    private func recommendations(_ shelves: [HomeShelf]) -> [HomeShelf] {
        var rows = HomeFeedModel.ordered(shelves)
        guard model.accounts.isSignedIn else { return rows }
        let history = Array((collectionsStore.history.value ?? []).prefix(150))
        let likes = Array((collectionsStore.library.value?.likedSongs ?? []).prefix(300))
        var weights: [String: Int] = [:]
        var known = Set<String>()
        func credit(_ name: String, _ points: Int) {
            let key = HomePersonalizationContext.normalizeArtist(name)
            if !key.isEmpty { weights[key, default: 0] += points }
        }
        for (index, song) in history.enumerated() {
            known.insert(song.videoId)
            credit(song.artist, index < 30 ? 3 : 1)
        }
        for song in likes {
            known.insert(song.videoId)
            credit(song.artist, 4)
        }
        guard !weights.isEmpty else { return rows }
        func affinity(_ item: ShelfItem) -> (artist: String, score: Int) {
            var best = (artist: "", score: 0)
            for part in item.subtitle.components(separatedBy: CharacterSet(charactersIn: "•·,，、")) {
                let key = HomePersonalizationContext.normalizeArtist(part)
                if let score = weights[key], score > best.score { best = (key, score) }
            }
            return best
        }
        var candidates: [(item: ShelfItem, artist: String, score: Int)] = []
        for index in rows.indices {
            let priority = HomeFeedModel.priority(rows[index])
            if priority == 0 { continue }
            if priority <= 2 {
                let ranked = rows[index].items.map { ($0, affinity($0).score) }
                rows[index].items = ranked.sorted { $0.1 > $1.1 }.map { $0.0 }
            }
            for item in rows[index].items {
                guard let id = item.videoId, !id.isEmpty, item.browseId == nil,
                      !known.contains(id) else { continue }
                let match = affinity(item)
                if match.score > 0 {
                    known.insert(id)
                    candidates.append((item, match.artist, match.score))
                }
            }
        }
        var counts: [String: Int] = [:]
        var picks: [ShelfItem] = []
        for entry in candidates.sorted(by: { $0.score > $1.score }) {
            guard counts[entry.artist, default: 0] < 2 else { continue }
            counts[entry.artist, default: 0] += 1
            picks.append(entry.item)
            if picks.count == 12 { break }
        }
        let title = LanguageBundle.isTraditionalChinese ? "從常聽歌手探索更多" : "More from your favorites"
        if picks.count >= 3, !rows.contains(where: { $0.title == title }) {
            let position = rows.firstIndex { HomeFeedModel.priority($0) >= 2 } ?? rows.endIndex
            rows.insert(HomeShelf(title: title, items: picks), at: position)
        }
        return rows
    }

    private func shelfList(_ shelves: [HomeShelf], width: CGFloat) -> some View {
        let libraryShelf = homeLibraryPlaylistsShelf()
        // When our top "你的媒體庫" shelf is displayed right beneath Recents, filter out any
        // duplicate "From your library / 你的媒體庫" shelf YouTube appends further down the feed.
        let available: [HomeShelf] = libraryShelf == nil
            ? shelves
            : shelves.filter { shelf in
                shelf.feedKey != libraryShelf?.feedKey && !HomeFeedModel.isDuplicateLibraryShelf(shelf.title)
            }
        var filteredShelves = recommendations(available)
        let live = model.liveRecents.forListener(collectionsStore.service.listenerKey)
        if !live.isEmpty {
            let ids = Set(live.map(\.videoId))
            var shelf = HomeShelf(title: Self.recentsTitle, items: [])
            if let i = filteredShelves.firstIndex(where: { $0.feedKey == "recents" }) {
                shelf = filteredShelves.remove(at: i)
            }
            let recent = live.map {
                ShelfItem(title: $0.title, subtitle: $0.artist, thumbnailUrl: $0.thumbnailUrl,
                          videoId: $0.videoId, browseId: nil)
            }
            shelf.items = recent + shelf.items.filter { !ids.contains($0.videoId ?? "") }
            filteredShelves.insert(shelf, at: 0)
        }
        let leadsWithRecents = filteredShelves.first?.title.caseInsensitiveCompare(Self.recentsTitle) == .orderedSame
        let albumsShelfIndex = filteredShelves.firstIndex { HomeFeedModel.isAlbumsOrNewReleasesShelf($0.title) }
        let seasonalInsertIndex: Int? = {
            if let albumsShelfIndex { return albumsShelfIndex }
            guard !filteredShelves.isEmpty else { return nil }
            return min(filteredShelves.count - 1, leadsWithRecents ? 2 : 1)
        }()
        return LazyVStack(alignment: .leading, spacing: 0) {
            if feed.recentlyPlayedLoading && !leadsWithRecents {
                RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: width)
            }
            if !leadsWithRecents, let libraryShelf {
                HomeShelfRow(shelf: libraryShelf, onOpen: openLibraryPlaylist, onMenu: openMenu)
                    .accessibilityIdentifier("home.libraryPlaylists")
            }
            // Keyed by unique `feedKey` so SwiftUI never reshuffles shelves during pagination.
            ForEach(Array(filteredShelves.enumerated()), id: \.element.feedKey) { index, shelf in
                shelfView(index: index, shelf: shelf, width: width)
                    .onAppear {
                        feed.shelfAppeared(shelf.feedKey, catalog: model.repository)
                    }
                    .onDisappear { feed.shelfDisappeared(shelf.feedKey) }
                    .prefetchingShelfCovers(after: index, in: filteredShelves)
                if index == 0, leadsWithRecents, let libraryShelf {
                    HomeShelfRow(shelf: libraryShelf, onOpen: openLibraryPlaylist, onMenu: openMenu)
                        .accessibilityIdentifier("home.libraryPlaylists")
                }
                if index == seasonalInsertIndex {
                    SeasonalPlaylistShelfView(
                        theme: seasonalStore.theme,
                        items: seasonalStore.items,
                        isLoading: seasonalStore.isLoading,
                        onOpen: { item in openItem(item, shelfTitle: seasonalStore.theme.localizedTitle) },
                        onMenu: openMenu
                    )
                }
            }
            if feed.loadingMore {
                ShelfCardsSkeleton()
            }
        }
        .onChange(of: feed.loadingMore) { _, busy in
            // A page that settled with the tail still on screen asks for the next one after a
            // short debounce, without mutating view state mid-scroll.
            if !busy { feed.scheduleLoadMoreIfNearEnd(model.repository) }
        }
    }

    /// Horizontal "你的媒體庫 / Playlists" shelf sourced from Pinned Playlists + account playlists.
    private func homeLibraryPlaylistsShelf() -> HomeShelf? {
        guard model.accounts.isSignedIn else { return nil }
        let items = collectionsStore.homePlaylistItems(pinnedIds: settings.pinnedPlaylists)
        guard !items.isEmpty else { return nil }
        let title = LanguageBundle.isTraditionalChinese ? "你的媒體庫" : L10n.playlists
        return HomeShelf(title: title, items: items)
    }

    private func openLibraryPlaylist(_ item: ShelfItem) {
        if let browse = item.asBrowseItem() {
            model.router.open(AppRoute.browse(browse.browseId, seed: browse))
        } else {
            openItem(item, shelfTitle: L10n.playlists)
        }
    }

    @ViewBuilder
    private func shelfView(index: Int, shelf: HomeShelf, width: CGFloat) -> some View {
        let open: (ShelfItem) -> Void = { item in openItem(item, shelfTitle: shelf.title) }
        if index == 0 && shelf.title.caseInsensitiveCompare(Self.recentsTitle) == .orderedSame {
            RecentShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else if index == 0 && !feed.recentlyPlayedLoading {
            // The loading skeleton already owns the hero slot until Recents lands.
            HeroShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else {
            HomeShelfRow(shelf: shelf, onOpen: open, onMenu: openMenu)
        }
    }

    /// The Recents shelf's title as the repository names it (HomeScreen.kt's `RECENTS_TITLE`).
    static let recentsTitle = "Recents"

    private func reload() {
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        let signedIn = model.accounts.isSignedIn
        feed.resetVisibility()
        // Unstructured, like Android's viewModelScope: leaving the tab mid-load must not cancel
        // the requests and strand the page on its skeleton.
        Task {
            await feed.load(catalog, listener: listener, signedIn: signedIn)
            refreshPersonalization()
        }
    }

    private func refreshPersonalization() {
        feed.updatePersonalization(
            library: collectionsStore.library.value,
            history: collectionsStore.history.value ?? [],
            repository: model.repository,
            signedIn: model.accounts.isSignedIn
        )
    }

    /// MainActivity's Home `onItemClick`: a song card starts a one-off from itself; any other card
    /// opens its page.
    private func openItem(_ item: ShelfItem, shelfTitle: String) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: shelfTitle, type: .home))
    }

    /// MainActivity's `onShelfLongPress`.
    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

extension HomeShelf {
    /// A shelf's identity in a feed: titles are unique there (the feed de-duplicates by title).
    var feedKey: String { title.lowercased() }
}

/// Common.kt's `SignInBanner`: a rounded panel inviting the guest to sign in.
struct SignInBanner: View {
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side as on Android; at the accessibility text sizes the button drops under the
        // text, or the pair runs off the screen's edge.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.signInYoutubeMusic)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                Text(L10n.personalizedRecommendations)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.signIn, action: onSignIn)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture(perform: onSignIn)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSignIn() }
        .accessibilityIdentifier("home.signInBanner")
    }
}

/// Common.kt's `MessageState`: a centred line of text and, optionally, one action under it.
struct BrowseMessage: View {
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrowseMetrics.gutter + 12)
        .padding(.vertical, 48)
        .accessibilityIdentifier("browse.message")
    }
}
