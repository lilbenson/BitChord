import BitChordCore
import InnerTube
import os
import PlaybackQueue
import Replay
import SwiftUI

private let homeScreenLog = Logger(subsystem: "com.music.bitchord", category: "HomeScreen")

/// Home (ports ui/screens/HomeScreen.kt and how MainActivity.kt places it on the Home tab).
///
/// Top to bottom, as on Android: the page title ("Listen Now", here the navigation bar's large
/// title — the iOS form of a big in-list heading that hands over to the bar as it scrolls away),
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
    @Environment(\.scenePhase) private var scenePhase
    @State private var feed = HomeFeedModel()
    @State private var topPicks = TopPicksModel()
    @State private var replayYear: ReplayYearModel?
    @State private var presentedReplayYear: PresentedReplayYear?
    @State private var isScrolling = false
    /// The shelves on screen (by `feedKey`), so paging only runs while the tail is in view.
    @State private var onScreen: Set<String> = []
    @State private var contentWidth: CGFloat = UIScreen.main.bounds.width

    private var showTopPicks: Bool { !settings.hideTopPicks }

    var body: some View {
        let state = feed.state
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                homeHeader
                if !model.accounts.isSignedIn {
                    SignInBanner { model.router.present(.googleSignIn) }
                        .padding(.bottom, 8)
                }
                topPicksSection
                // Each state gets a container of its own. The shell's version switched states
                // inside one LazyVStack, skeletons as `ForEach(0..<4, id: \.self)` and shelves as
                // `ForEach(…, id: \.offset)`: the same ids, so the lazy stack kept the skeleton
                // rows it already had and Home stayed on its skeleton over a loaded feed.
                switch state {
                case .loading:
                    VStack(alignment: .leading, spacing: 0) {
                        if feed.recentlyPlayedLoading {
                            RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: contentWidth)
                            // Recents owns the leading layout while it loads, so the feed
                            // behind it starts with ordinary shelves rather than a hero.
                            FeedSkeleton(firstIsHero: false, width: contentWidth)
                        } else {
                            FeedSkeleton(firstIsHero: !showTopPicks, width: contentWidth)
                        }
                    }
                    .transition(.opacity)
                case .error(let message):
                    BrowseMessage(message: message, actionTitle: L10n.retry) { reload() }
                    // The feed needs a connection; what's already on the device doesn't.
                    Button(DownloadsText.offlineBackup) { model.router.open(.offlineBackup) }
                        .font(BrowseFont.title)
                        .buttonStyle(MonochromeCapsuleButtonStyle())
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("home.offlineBackup")
                case .success(let shelves):
                    shelfList(shelves, width: contentWidth)
                }
            }
            .frame(width: contentWidth, alignment: .leading)
            .padding(.bottom, 16)
        }
        .softTopScrollEdge()
        .collectionsListBottomInset()
        .modifier(ScrollPauseTrackingModifier(isScrolling: $isScrolling))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { contentWidth = width }
        }
        .refreshable {
            topPicks.resetForRefresh()
            await feed.refresh(model.repository, listener: model.accounts.listenerKey, signedIn: model.accounts.isSignedIn)
            refreshTopPicks()
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            #if DEBUG
            if BrowseDebugLaunch.take("explore") != nil || BrowseDebugLaunch.target == "moodGenre" {
                model.router.select(.explore)
            } else if BrowseDebugLaunch.target?.hasPrefix("radio") == true {
                model.router.select(.radio)
                if BrowseDebugLaunch.target == "radio" { _ = BrowseDebugLaunch.take("radio") }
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
            if SocialDebugLaunch.yearSlideIndex != nil && presentedReplayYear == nil {
                presentedReplayYear = PresentedReplayYear(model: SocialSamples.yearModel())
            }
            #endif
        }
        .task(id: model.accounts.listenerKey) {
            // A different listener (sign-in, profile switch, sign-out) gets their own feed.
            if !feed.isLoaded(for: model.accounts.listenerKey) {
                reload()
            }
            refreshReplayBadge()
            refreshTopPicks()
        }
        .onChange(of: feed.state.value?.count ?? 0) { _, _ in
            refreshTopPicks()
        }
        .onChange(of: showTopPicks) { _, visible in
            if visible { refreshTopPicks() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshReplayBadge() }
        }
        .fullScreenCover(item: $presentedReplayYear) { presented in
            ReplayYearStories(year: presented.model) {
                presentedReplayYear = nil
            }
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.home")
    }

    private var homeHeader: some View {
        HStack(alignment: .center, spacing: 14) {
            WaveMark(height: 31, tint: .primary)
            if let badge = replayBadge {
                ReplayYearButton(badge: badge, height: 22) {
                    guard let replayYear else { return }
                    model.player.pause()
                    presentedReplayYear = PresentedReplayYear(model: replayYear)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 2)
        .padding(.bottom, 14)
        .accessibilityIdentifier("home.header")
    }

    @ViewBuilder
    private var topPicksSection: some View {
        if showTopPicks {
            if let picks = topPicks.picks, !picks.isEmpty {
                TopPicksShelf(
                    picks: picks,
                    width: contentWidth,
                    listenerName: model.accounts.activeProfile?.name,
                    pausedForScroll: isScrolling,
                    onTap: openTopPick,
                    onMenu: openTopPickMenu
                )
            } else if topPicks.picks == nil && topPicks.loading {
                TopPicksSkeletonShelf(width: contentWidth)
            }
        }
    }

    private var replayBadge: ReplayYearBadge? {
        guard let replayYear else { return nil }
        return ReplayYearBadge(
            year: replayYear.year,
            artworkUrl: replayYear.summary.songs.first?.song.thumbnailUrl,
            contentDescription: BrowseStrings.replayYearOpen(String(replayYear.year))
        )
    }

    private func refreshReplayBadge() {
        guard let shownYear = ReplayYearModel.yearShown() else {
            replayYear = nil
            return
        }
        let stats = model.replayStats
        let facts = model.replayFacts
        Task {
            do {
                try await Task.sleep(for: .milliseconds(replayYear == nil ? 900 : 0))
                let built = await Task.detached(priority: .userInitiated) {
                    let data = stats.yearData(for: shownYear)
                    return data.summary.isEmpty ? nil : ReplayYearModel(data: data, facts: facts)
                }.value
                guard !Task.isCancelled else { return }
                replayYear = built
            } catch is CancellationError {
                return
            } catch {
                homeScreenLog.debug("Replay year badge refresh failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func refreshTopPicks() {
        guard showTopPicks else { return }
        topPicks.loadIfNeeded(
            catalog: model.repository,
            homeShelves: feed.state.value ?? [],
            listener: model.accounts.listenerKey,
            signedIn: model.accounts.isSignedIn,
            stats: model.replayStats
        )
    }

    private func shelfList(_ shelves: [HomeShelf], width: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if feed.recentlyPlayedLoading {
                RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: width)
            }
            // Keyed by position and title, like HomeScreen.kt's `shelf.title + index`.
            ForEach(Array(shelves.enumerated()), id: \.element.feedKey) { index, shelf in
                if index == 1 {
                    FindYourMoodShelf(
                        onMoodTap: { mood, title in
                            openTopPick(TopPicksModel.moodStation(for: mood), title: title)
                        },
                        onShowAll: { model.router.open(.moodGrid) }
                    )
                }
                shelfView(index: index, shelf: shelf, width: width, topPicksVisible: showTopPicks && !(topPicks.picks?.isEmpty ?? true))
                    .onAppear {
                        onScreen.insert(shelf.feedKey)
                        // Re-checked for every shelf that comes into view rather than on the edge
                        // of "the tail is visible": a page that appends a shelf or two leaves the
                        // list still near its end, and must ask again (HomeScreen.kt).
                        loadMoreIfNearEnd()
                    }
                    .onDisappear { onScreen.remove(shelf.feedKey) }
                    .prefetchingShelfCovers(after: index, in: shelves)
            }
            if shelves.count == 1 {
                FindYourMoodShelf(
                    onMoodTap: { mood, title in
                        openTopPick(TopPicksModel.moodStation(for: mood), title: title)
                    },
                    onShowAll: { model.router.open(.moodGrid) }
                )
            }
            if feed.loadingMore {
                ShelfCardsSkeleton()
            }
        }
        .onChange(of: feed.loadingMore) { _, busy in
            // A page that settled with the tail still on screen asks for the next one straight
            // away (HomeScreen.kt restarts its check on `loadingMore`). Only with the tail in view:
            // asking whenever a page settled would walk the whole feed with the reader at the top.
            if !busy { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.refreshing) { _, busy in
            if !busy { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.continuation) { _, token in
            if token != nil { loadMoreIfNearEnd() }
        }
    }

    @ViewBuilder
    private func shelfView(index: Int, shelf: HomeShelf, width: CGFloat, topPicksVisible: Bool) -> some View {
        let open: (ShelfItem) -> Void = { item in openItem(item, shelfTitle: shelf.title) }
        if index == 0 && shelf.title.caseInsensitiveCompare(Self.recentsTitle) == .orderedSame {
            RecentShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else if index == 0 && !feed.recentlyPlayedLoading && !topPicksVisible {
            // The loading skeleton or Top Picks owns the hero slot when present.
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
        onScreen.removeAll()
        // Unstructured, like Android's viewModelScope: leaving the tab mid-load must not cancel
        // the requests and strand the page on its skeleton.
        Task { await feed.load(catalog, listener: listener, signedIn: signedIn) }
    }

    /// HomeScreen.kt's paging check: nothing in flight (a continuation page or a first-page
    /// request), a page left to ask for, and one of the last three shelves on screen.
    private func loadMoreIfNearEnd() {
        guard !feed.loadingMore, feed.continuation != nil, let shelves = feed.state.value else { return }
        guard shelves.suffix(3).contains(where: { onScreen.contains($0.feedKey) }) else { return }
        let catalog = model.repository
        Task { await feed.loadMore(catalog) }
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

    private func openTopPick(_ pick: TopPick, title: String) {
        if pick.kind == .latestRelease, let browseId = pick.browseId {
            let item = BrowseItem(
                browseId: browseId,
                title: pick.title,
                subtitle: pick.subtitle,
                thumbnailUrl: pick.images.first,
                type: BrowseType.of(browseId: browseId)
            )
            model.router.open(AppRoute.item(item))
            return
        }
        let catalog = model.repository
        let signedIn = model.accounts.isSignedIn
        Task {
            let songs = await TopPicksModel.stationQueue(for: pick, catalog: catalog, signedIn: signedIn)
            guard !Task.isCancelled else { return }
            if songs.isEmpty {
                model.player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
                homeScreenLog.debug("Top Pick station queue returned empty for \(title, privacy: .public)")
            } else {
                model.player.play(songs, source: QueueSource(title: title, type: .home))
            }
        }
    }

    private func openTopPickMenu(_ pick: TopPick) {
        guard pick.kind == .latestRelease, let browseId = pick.browseId else { return }
        let item = ShelfItem(
            title: pick.title,
            subtitle: pick.subtitle,
            thumbnailUrl: pick.images.first,
            videoId: nil,
            browseId: browseId
        )
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

private struct PresentedReplayYear: Identifiable {
    let id = UUID()
    let model: ReplayYearModel
}

private struct ScrollPauseTrackingModifier: ViewModifier {
    @Binding var isScrolling: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                let scrolling = phase.isScrolling
                if scrolling != isScrolling {
                    isScrolling = scrolling
                }
            }
        } else {
            content
        }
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
                .font(BrowseFont.label)
                .buttonStyle(MonochromeCapsuleButtonStyle(horizontalPadding: 16, verticalPadding: 8))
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
