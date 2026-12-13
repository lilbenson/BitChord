import BitChordCore
import SwiftUI

// Ports the scaffold of MainActivity.kt: four tabs (FloatingBottomBar), each with its own page
// stack, the mini player riding above the tab bar, the queue-action toast, sheets over everything,
// and Now Playing rising from the mini player.
//
// In landscape, replaces the stacked bottom TabBar + MiniPlayer with a left vertical Sidebar Rail
// that houses both the navigation tabs and a compact MiniPlayer dock at its foot, leaving the
// right-hand content (such as split-column playlist track lists) unobstructed from top to bottom.

/// The app's tab shell.
struct RootTabView: View {
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var downloadsReady = false
    @State private var isLandscape = false
    /// Tabs the user has actually visited in landscape; avoids eagerly mounting unvisited tabs
    /// (especially Search) in the background ZStack on rotation.
    @State private var mountedLandscapeTabs: Set<AppTab> = []

    var body: some View {
        @Bindable var router = router
        Group {
            if isLandscape {
                landscapeShell
            } else {
                portraitShell
            }
        }
        .sheet(item: $router.sheet) { sheet in
            presented(SheetDestination(sheet: sheet))
        }
        .fullScreenCover(isPresented: router.nowPlaying.presentation) {
            // Not themed: the player is always dark, and a forced Light theme from here would
            // compete with its own `.preferredColorScheme(.dark)`.
            presented(NowPlayingScreen(), themed: false)
                // The tabs stay drawn under the player, so pulling it down shows them.
                .presentationBackground(.clear)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom }) {
            router.nowPlaying.travel = $0
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height && $0.size.width >= 600 }) { next in
            if next != isLandscape {
                isLandscape = next
                if next {
                    mountedLandscapeTabs.insert(router.selectedTab)
                }
                // Dismiss any stray keyboard on orientation change when not actively on Search (Explore tab).
                if router.selectedTab != .explore {
                    dismissKeyboard()
                }
            }
        }
        .onChange(of: router.selectedTab) { _, tab in
            if isLandscape {
                mountedLandscapeTabs.insert(tab)
            }
            if tab != .explore {
                dismissKeyboard()
            }
        }
        .onChange(of: player.currentSong == nil) { _, nothingLoaded in
            // The queue was cleared under an open player.
            if nothingLoaded { router.nowPlaying.close() }
        }
        .environment(\.downloadsReady, downloadsReady)
        // The account menu's answer for the identity requests act as (MainViewModel's
        // `loadAccount` after every identity change): the top bar's photo and the account card.
        .task(id: model.accounts.listenerKey) {
            guard model.accounts.isSignedIn, model.accounts.account == nil else { return }
            await model.accounts.refreshAccount()
        }
        .task {
            // AppModel opens the download manager a moment after launch, off the first frame; the
            // top bar's batch indicator reads it only after that.
            try? await Task.sleep(for: .seconds(2.5))
            downloadsReady = true
        }
        #if DEBUG
        .task { openAccountDebugTarget() }
        .dockProbe()
        #endif
    }

    @ViewBuilder
    private var portraitShell: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            iOS26PortraitShell
        } else {
            legacyPortraitShell
        }
        #else
        legacyPortraitShell
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var iOS26PortraitShell: some View {
        let tabView = TabView(selection: tabSelection) {
            Tab(AppTab.home.title, systemImage: AppTab.home.symbol, value: AppTab.home) {
                TabStack(tab: .home, showsBottomAccessory: false, showsQueueNoticeOnly: true)
            }
            Tab(AppTab.library.title, systemImage: AppTab.library.symbol, value: AppTab.library) {
                TabStack(tab: .library, showsBottomAccessory: false, showsQueueNoticeOnly: true)
            }
            Tab(AppTab.search.title, systemImage: AppTab.search.symbol, value: AppTab.search) {
                TabStack(tab: .search, showsBottomAccessory: false, showsQueueNoticeOnly: true)
            }
            // Detached trailing Search circle (Apple Music iOS 26 layout): collapses on scroll down
            // into [Active Tab Circle] + [Inline MiniPlayer] + [Search Circle] on one native spring.
            Tab(AppTab.explore.title, systemImage: AppTab.explore.symbol, value: AppTab.explore, role: .search) {
                TabStack(tab: .explore, showsBottomAccessory: false, showsQueueNoticeOnly: true)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)

        return applyIOS26BottomAccessory(to: tabView)
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func applyIOS26BottomAccessory<Content: View>(to content: Content) -> some View {
        #if compiler(>=6.2.1)
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: player.currentSong != nil) {
                IOS26MiniPlayerAccessory(tab: router.selectedTab)
            }
        } else {
            content.tabViewBottomAccessory {
                if player.currentSong != nil {
                    IOS26MiniPlayerAccessory(tab: router.selectedTab)
                }
            }
        }
        #else
        content.tabViewBottomAccessory {
            if player.currentSong != nil {
                IOS26MiniPlayerAccessory(tab: router.selectedTab)
            }
        }
        #endif
    }
    #endif

    private var legacyPortraitShell: some View {
        TabView(selection: tabSelection) {
            ForEach(AppTab.allCases) { tab in
                TabStack(tab: tab, showsBottomAccessory: true)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
    }

    private var landscapeShell: some View {
        let visibleTabs = mountedLandscapeTabs.union([router.selectedTab])
        return HStack(spacing: 0) {
            LandscapeSidebarRail(selection: tabSelection)
            ZStack {
                ForEach(AppTab.allCases) { tab in
                    if visibleTabs.contains(tab) {
                        TabStack(tab: tab, showsBottomAccessory: false)
                            .opacity(router.selectedTab == tab ? 1 : 0)
                            .allowsHitTesting(router.selectedTab == tab)
                            .accessibilityHidden(router.selectedTab != tab)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if let notice = player.notice {
                    QueueNoticeView(notice: notice)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: notice.id) {
                            try? await Task.sleep(for: .seconds(2.5))
                            guard player.notice?.id == notice.id else { return }
                            withAnimation(.easeOut(duration: 0.25)) { player.notice = nil }
                        }
                }
            }
            .animation(.spring(duration: 0.3), value: player.notice?.id)
        }
    }

    /// A sheet or cover hung from the TabView, given the environment this view reads. On a Mac
    /// (Catalyst) such a presentation does not inherit it, and its first view reading `AppModel`
    /// stops the app. Passed on from what is here rather than rebuilt from `AppModel`, so a host
    /// that wires its own player or settings keeps them.
    private func presented<Content: View>(_ content: Content, themed: Bool = true) -> some View {
        content
            .environment(model)
            .environment(router)
            .environment(player)
            .environment(settings)
            .environment(likeState)
            .environment(searchHistory)
            .environment(\.locale, locale)
            .environment(\.layoutDirection, layoutDirection)
            // Light and Dark force the theme on presented screens too (Theme.kt).
            .preferredColorScheme(themed ? settings.themeMode.colorScheme : nil)
    }

    #if DEBUG
    /// `-accountOpen …` (AccountDebugLaunch): the account pages open on the Home tab, stacked the
    /// way they are reached (Settings → Account & integrations → Discord).
    private func openAccountDebugTarget() {
        switch AccountDebugLaunch.target {
        case .account, .listenBrainzToken, .lastfmLogin:
            router.open(.settings)
            router.open(.account)
        case .discord, .discordToken, .discordStatus, .discordLogin:
            router.open(.settings)
            router.open(.account)
            router.open(.discord)
        case .profiles: router.present(.profileSwitcher)
        case .signIn: router.present(.googleSignIn)
        case .library: router.selectedTab = .library
        case nil: break
        }
    }
    #endif

    /// Goes through the router so re-selecting a tab pops it to its root and the Search tab
    /// focuses its field.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { router.selectedTab },
            set: { tab in
                if tab != router.selectedTab { Haptics.shared.play(.select) }
                router.select(tab)
            }
        )
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Vertical navigation rail on the leading edge in landscape, distributing the four top-level
/// tabs evenly across the available height above the compact album-cover mini player dock.
private struct LandscapeSidebarRail: View {
    @Binding var selection: AppTab

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(AppTab.allCases) { tab in
                    Spacer(minLength: 4)
                    sidebarTabButton(tab)
                }
                Spacer(minLength: 4)
            }
            .frame(maxHeight: .infinity)

            if let song = player.currentSong {
                LandscapeMiniPlayerDock(song: song, tab: selection)
                    .padding(.top, 6)
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(width: 74)
        .frame(maxHeight: .infinity)
        .background {
            FrostedBackground(reduceBlur: settings.reduceDynamicBlur)
                .ignoresSafeArea(edges: [.vertical, .leading])
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 0.5)
                .ignoresSafeArea(edges: .vertical)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.88), value: player.currentSong == nil)
    }

    private func sidebarTabButton(_ tab: AppTab) -> some View {
        let active = selection == tab
        return Button {
            selection = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 18, weight: active ? .semibold : .regular))
                    .frame(height: 20)
                Text(tab.title)
                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? AppTheme.accentRed : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? AppTheme.accentRed.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(tab.accessibilityID)
    }
}

/// Minimal rounded-square album artwork docked at the foot of ``LandscapeSidebarRail``.
/// Tapping opens Now Playing, and reports its window frame for all tabs so the dock transition
/// always launches from and lands directly on the bottom-left artwork regardless of active tab.
private struct LandscapeMiniPlayerDock: View {
    let song: Song
    let tab: AppTab

    @Environment(AppRouter.self) private var router
    @State private var lastRect: CGRect = .zero

    private static let corner: CGFloat = 10

    var body: some View {
        Button {
            if lastRect != .zero {
                reportForAllTabs(lastRect)
            }
            router.nowPlaying.open()
        } label: {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: Self.corner)
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                .opacity(router.nowPlaying.coversMiniArt ? 0 : 1)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                    guard rect.width > 0, rect.height > 0 else { return }
                    lastRect = rect
                    reportForAllTabs(rect)
                }
        }
        .buttonStyle(SidebarArtworkButtonStyle())
        .onChange(of: tab) { _, _ in
            if lastRect != .zero { reportForAllTabs(lastRect) }
        }
        .accessibilityLabel("\(song.title), \(song.artist)")
        .accessibilityHint(L10n.nowPlaying)
        .accessibilityIdentifier("miniPlayer")
    }

    private func reportForAllTabs(_ rect: CGRect) {
        let art = MiniArt(rect: rect, corner: Self.corner)
        for eachTab in AppTab.allCases {
            router.nowPlaying.reportMiniArt(art, on: eachTab)
        }
    }
}

private struct SidebarArtworkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// One tab: its root screen in a NavigationStack over the router's path for it, with the mini
/// player and the queue notice inset above the tab bar so every page scrolls clear of them.
struct TabStack: View {
    let tab: AppTab
    var showsBottomAccessory: Bool = true
    var showsQueueNoticeOnly: Bool = false
    @Environment(AppRouter.self) private var router

    var body: some View {
        NavigationStack(path: pathBinding) {
            root
                .appTopBar(TopBarPlacement(tab: tab, route: nil, path: router.path(for: tab)))
                .navigationDestination(for: AppRoute.self) { route in
                    RouteDestination(route: route)
                        .appTopBar(TopBarPlacement(tab: tab, route: route, path: router.path(for: tab)))
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsBottomAccessory {
                BottomAccessory(tab: tab)
            }
        }
        .overlay(alignment: .bottom) {
            if showsQueueNoticeOnly {
                QueueNoticeOverlay()
            }
        }
    }

    private var pathBinding: Binding<[AppRoute]> {
        Binding(get: { router.path(for: tab) }, set: { router.setPath($0, for: tab) })
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeScreen()
        case .explore: ExploreScreen()
        case .library: LibraryScreen()
        case .search: SettingsScreen()
        }
    }
}

/// The queue notice and the mini player, stacked above the tab bar (iOS 17–18 fallback).
private struct BottomAccessory: View {
    let tab: AppTab
    @Environment(PlayerController.self) private var player

    var body: some View {
        VStack(spacing: 8) {
            if let notice = player.notice {
                QueueNoticeView(notice: notice)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(2.5))
                        guard player.notice?.id == notice.id else { return }
                        withAnimation(.easeOut(duration: 0.25)) { player.notice = nil }
                    }
            }
            if player.currentSong != nil {
                MiniPlayer(tab: tab)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, player.currentSong == nil && player.notice == nil ? 0 : 8)
        .animation(.spring(duration: 0.3), value: player.notice?.id)
        .animation(.spring(duration: 0.3), value: player.currentSong == nil)
    }
}

/// Queue toast overlay for iOS 26 portrait tabs (where MiniPlayer lives in `.tabViewBottomAccessory`).
private struct QueueNoticeOverlay: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        Group {
            if let notice = player.notice {
                QueueNoticeView(notice: notice)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(2.5))
                        guard player.notice?.id == notice.id else { return }
                        withAnimation(.easeOut(duration: 0.25)) { player.notice = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.3), value: player.notice?.id)
    }
}

#if compiler(>=6.2)
/// Bridges iOS 26's `@Environment(\.tabViewBottomAccessoryPlacement)` into ``MiniPlayer`` so
/// scrolling down smoothly collapses the mini player to compact inline mode (artwork + title/artist
/// + play/pause, hiding the Next button) alongside the minimized tab bar.
@available(iOS 26.0, *)
private struct IOS26MiniPlayerAccessory: View {
    let tab: AppTab
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(
            tab: tab,
            isInline: placement == .inline,
            usesSystemContainer: true
        )
    }
}
#endif

/// The screen for a pushed route.
struct RouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .album(let browseId, let seed), .playlist(let browseId, let seed):
            AlbumPlaylistScreen(browseId: browseId, seed: seed)
        case .artist(let browseId, let seed):
            ArtistScreen(browseId: browseId, seed: seed)
        case .moodGenre(let moodGenre):
            MoodGenreScreen(moodGenre: moodGenre)
        case .history:
            HistoryScreen()
        case .offlineBackup:
            OfflineBackupScreen()
        case .folder(let folder):
            DownloadsScreen(folder: folder)
        case .networkLibrary(let kind):
            NetworkLibraryScreen(kind: kind)
        case .settings:
            SettingsScreen()
        case .equalizer:
            EqualizerScreen()
        case .sources:
            SourcesScreen()
        case .account:
            AccountScreen()
        case .discord:
            DiscordScreen()
        case .listenTogether:
            ListenTogetherScreen()
        case .replay:
            ReplayScreen()
        case .libraryShowAll(let browseId, let title):
            LibraryShowAllScreen(browseId: browseId, title: title)
        }
    }
}

/// The view for a sheet.
struct SheetDestination: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .songActions(let song):
            SongActionsSheet(song: song)
                .presentationDetents([.medium, .large])
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.medium, .large])
        case .downloadManager:
            DownloadManagerSheet()
                .presentationDetents([.medium, .large])
        case .lyricsSources:
            LyricsSourcesSheet()
        case .lyricsProvider:
            LyricsProviderSheet()
                .presentationDetents([.medium, .large])
        case .lyricsOffset:
            LyricsOffsetSheet()
                .presentationDetents([.medium])
        case .translationLanguage:
            TranslationLanguageSheet()
        case .profileSwitcher:
            ProfileSwitcher()
                .presentationDetents([.medium, .large])
        case .googleSignIn:
            // Android covers the whole app; a full-height sheet is the iOS form of an in-app
            // sign-in page, and swiping it down is the back gesture that closed Android's.
            GoogleSignInScreen()
                .presentationDetents([.large])
        case .partyInvite:
            NavigationStack { ListenTogetherScreen() }
        }
    }
}
