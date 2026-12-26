import BitChordCore
import SwiftUI
import UIKit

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
    @State private var bottomSafeInset: CGFloat = 0
    /// Tabs the user has actually visited; avoids eagerly mounting unvisited tabs (especially
    /// Explore/Search) on launch or rotation while keeping NavigationStacks alive across portrait
    /// and landscape transitions.
    @State private var mountedTabs: Set<AppTab> = []
    @State private var bottomChrome = BottomChromeState()
    /// True while the software keyboard is up or animating down. Kept true until
    /// `keyboardDidHideNotification` so intermediate dismissal frames never leak into `bottomSafeInset`.
    @State private var keyboardVisible = false
    /// Tracks whether a keyboard session occurred since the portrait chrome last settled, so we can
    /// cleanly clear any residual iOS keyboard-avoidance offset once dismissal finishes.
    @State private var hadKeyboardSession = false
    /// Incremented only after a keyboard session ends (or after leaving a tab with an open keyboard)
    /// to force the portrait bottom chrome container to re-anchor cleanly at the physical bottom edge.
    @State private var bottomChromeResetToken = 0
    @State private var keyboardSettleTask: Task<Void, Never>?

    var body: some View {
        @Bindable var router = router
        ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                if isLandscape {
                    LandscapeSidebarRail(selection: tabSelection)
                }
                tabContentStack
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if isLandscape {
                            QueueNoticeOverlay(bottomPadding: 12)
                        }
                    }
            }

            if !isLandscape {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    FloatingPortraitBottomChrome(selection: tabSelection, bottomSafeInset: bottomSafeInset)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                }
                .id(bottomChromeResetToken)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea([.container, .keyboard], edges: .bottom)
            }
        }
        // Root of everything that hosts the custom TabBar + MiniPlayer: the keyboard must never
        // push the bottom chrome up or leave it stranded mid-screen. The home-indicator (container)
        // inset is read directly from the key UIWindow so keyboard height never pollutes it.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onAppear {
            syncBottomSafeInset()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardSettleTask?.cancel()
            keyboardSettleTask = nil
            keyboardVisible = true
            hadKeyboardSession = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            // Keep `keyboardVisible = true` while the hide animation is still running so intermediate
            // safe-area readings during interactive or animated dismissal cannot shift the bottom bar.
            hadKeyboardSession = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardSettleTask?.cancel()
            keyboardSettleTask = nil
            keyboardVisible = false
            syncBottomSafeInset()
            if hadKeyboardSession {
                hadKeyboardSession = false
                if !isLandscape {
                    bottomChromeResetToken &+= 1
                }
            }
        }
        .environment(bottomChrome)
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
        .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.bottom }) { inset in
            // Prefer the hardware key UIWindow inset (which never includes the keyboard). Only fall
            // back to geometry readings when the keyboard is fully hidden and within realistic
            // Home Indicator bounds (<= 44 pt).
            if let hardwareInset = Self.windowBottomSafeInset() {
                if abs(hardwareInset - bottomSafeInset) > 0.5 {
                    bottomSafeInset = hardwareInset
                }
                return
            }
            guard !keyboardVisible, inset <= 44 else { return }
            if abs(inset - bottomSafeInset) > 0.5 {
                bottomSafeInset = inset
            }
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height && $0.size.width >= 600 }) { next in
            if next != isLandscape {
                isLandscape = next
                bottomChrome.expand()
                syncBottomSafeInset()
                // Dismiss any stray keyboard on orientation change when not actively on Search (Explore tab).
                if router.selectedTab != .explore {
                    dismissKeyboard()
                }
            }
        }
        .onChange(of: router.selectedTab) { oldTab, tab in
            mountedTabs.insert(tab)
            bottomChrome.expand()
            if oldTab != tab {
                let hadKeyboard = keyboardVisible || hadKeyboardSession
                dismissKeyboard()
                syncBottomSafeInset()
                if hadKeyboard {
                    scheduleKeyboardSettle()
                }
            }
        }
        .onChange(of: router.nowPlaying.isPresented) { _, presented in
            if !presented {
                syncBottomSafeInset()
            }
        }
        .onChange(of: router.path(for: router.selectedTab).count) { _, _ in
            bottomChrome.expand()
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

    /// Persistent per-tab NavigationStacks shared across portrait and landscape so orientation
    /// changes never tear down active screens or reset scroll/load state.
    private var tabContentStack: some View {
        let visibleTabs = mountedTabs.union([router.selectedTab])
        return ZStack {
            ForEach(AppTab.allCases) { tab in
                if visibleTabs.contains(tab) {
                    TabStack(tab: tab, showsBottomAccessory: false, showsQueueNoticeOnly: false)
                        .environment(\.isActiveBottomChromeTab, !isLandscape && router.selectedTab == tab)
                        .opacity(router.selectedTab == tab ? 1 : 0)
                        .allowsHitTesting(router.selectedTab == tab)
                        .accessibilityHidden(router.selectedTab != tab)
                }
            }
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
                bottomChrome.expand()
            }
        )
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func syncBottomSafeInset() {
        guard let inset = Self.windowBottomSafeInset() else { return }
        if abs(inset - bottomSafeInset) > 0.5 {
            bottomSafeInset = inset
        }
    }

    /// Fallback re-anchor if a hidden tab resigned first responder during a tab switch and UIKit
    /// skipped or coalesced `keyboardDidHideNotification`.
    private func scheduleKeyboardSettle() {
        keyboardSettleTask?.cancel()
        keyboardSettleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            keyboardVisible = false
            syncBottomSafeInset()
            if hadKeyboardSession {
                hadKeyboardSession = false
                if !isLandscape {
                    bottomChromeResetToken &+= 1
                }
            }
        }
    }

    /// Reads the physical Home Indicator bottom safe-area inset directly from the active key
    /// `UIWindow`, which is strictly unaffected by software keyboard height.
    private static func windowBottomSafeInset() -> CGFloat? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let keyWindow = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        guard let inset = keyWindow?.safeAreaInsets.bottom else { return nil }
        return min(max(inset, 0), 44)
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

/// A real scroll row so a collapsed navigation title cannot float over artwork.
struct ScrollingTabHeading: View {
    let title: String
    @Environment(\.verticalSizeClass) private var verticalSize

    var body: some View {
        Text(title)
            .font(verticalSize == .compact ? .title2.bold() : .largeTitle.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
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
        case .search: SettingsScreen(isTabRoot: true)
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

/// Queue toast overlay floating cleanly above the bottom chrome.
private struct QueueNoticeOverlay: View {
    var bottomPadding: CGFloat = 12
    @Environment(PlayerController.self) private var player

    var body: some View {
        Group {
            if let notice = player.notice {
                QueueNoticeView(notice: notice)
                    .padding(.bottom, bottomPadding)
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

/// Portrait floating bottom chrome matching Apple Music (iOS 26):
/// - Expanded: two compact stacked frosted capsules hugged cleanly above the Home Indicator —
///   52pt MiniPlayer (6pt gap) above the 52pt 4-tab bar strictly ordered Home -> Explore -> Library -> Settings.
/// - Collapsed (on scroll down): single symmetric 48pt row of
///   `[Active Tab Circle] + [Compact MiniPlayer] + [Search Circle]`, driven by one unified spring
///   and a single persistent MiniPlayer instance so Play/Pause never drifts or overlaps text.
private struct FloatingPortraitBottomChrome: View {
    @Binding var selection: AppTab
    let bottomSafeInset: CGFloat

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(BottomChromeState.self) private var bottomChrome
    @Environment(\.colorScheme) private var colorScheme

    @State private var tabBarWidth: CGFloat = 0
    @State private var isDraggingTabBar = false
    @State private var dragTabX: CGFloat = 0
    @State private var hoveredTab: AppTab?
    @State private var dragStartTab: AppTab?
    @State private var dragCrossedTab = false
    @GestureState private var tabBarDragActive = false

    private static let barHeight: CGFloat = 52
    private static let compactHeight: CGFloat = 48
    private static let verticalGap: CGFloat = 6
    private static let horizontalGap: CGFloat = 8

    /// Places the bottom edge of the chrome ~5pt above the Home Indicator pill (which occupies the
    /// bottom ~13pt of the 34pt safe area on Face ID iPhones) instead of stacking on top of the
    /// full 34pt safe-area inset.
    private var bottomEdgePadding: CGFloat {
        let clamped = min(max(bottomSafeInset, 0), 44)
        return clamped > 0 ? max(17, clamped - 16) : 8
    }

    var body: some View {
        let collapsed = bottomChrome.isCollapsed
        let hasSong = player.currentSong != nil
        let bottomOffset: CGFloat = collapsed ? 0 : (Self.barHeight + Self.verticalGap)
        let horizontalInset: CGFloat = collapsed ? (Self.compactHeight + Self.horizontalGap) : 0

        VStack(spacing: 8) {
            QueueNoticeOverlay(bottomPadding: 0)

            ZStack(alignment: .bottom) {
                expandedTabBar(collapsed: collapsed)
                    .scaleEffect(collapsed ? 0.90 : 1, anchor: .bottom)
                    .opacity(collapsed ? 0 : 1)
                    .allowsHitTesting(!collapsed)
                    .accessibilityHidden(collapsed)

                HStack(spacing: 0) {
                    collapsedLeadingButton
                    Spacer(minLength: 0)
                    collapsedSearchButton
                }
                .scaleEffect(collapsed ? 1 : 0.84, anchor: .bottom)
                .opacity(collapsed ? 1 : 0)
                .allowsHitTesting(collapsed)
                .accessibilityHidden(!collapsed)

                if hasSong {
                    MiniPlayer(tab: selection, isInline: collapsed, usesSystemContainer: true)
                        .padding(.horizontal, horizontalInset)
                        .padding(.bottom, bottomOffset)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, AppTheme.gutter)
            .frame(maxWidth: AppTheme.floatingBarMaxWidth)
            .padding(.bottom, bottomEdgePadding)
        }
        .background(alignment: .bottom) {
            BottomFadeScrim(height: collapsed ? 76 : (hasSong ? 136 : 86))
                .ignoresSafeArea([.container, .keyboard], edges: .bottom)
        }
        .animation(BottomChromeState.spring, value: collapsed)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: hasSong)
    }

    private func expandedTabBar(collapsed: Bool) -> some View {
        let shape = Capsule(style: .continuous)
        let tabs: [AppTab] = AppTab.allCases
        let count: Int = max(tabs.count, 1)
        let inset: CGFloat = 4
        let trackWidth: CGFloat = max(tabBarWidth - inset * 2, 1)
        let slotWidth: CGFloat = trackWidth / CGFloat(count)
        let activeTab: AppTab = hoveredTab ?? selection
        let selectedIndex: Int = tabs.firstIndex(of: selection) ?? 0
        let restingX: CGFloat = CGFloat(selectedIndex) * slotWidth
        let clampedCenter: CGFloat = min(max(dragTabX, slotWidth / 2), max(trackWidth - slotWidth / 2, slotWidth / 2))
        let draggedX: CGFloat = clampedCenter - slotWidth / 2
        let indicatorX: CGFloat = isDraggingTabBar ? draggedX : restingX

        return ZStack(alignment: .leading) {
            // Sliding iOS 26 Apple Music Liquid Glass lens: continuously tracks fingertip X at
            // 120 Hz while lifted & magnified (~1.16x–1.18x), snapping smoothly onto the chosen
            // tab only upon finger release so passing middle tabs never triggers premature reloads.
            if tabBarWidth > inset * 2 {
                tabIndicatorPill(width: slotWidth, x: inset + indicatorX)
            }

            HStack(spacing: 0) {
                ForEach(tabs) { tab in
                    let highlighted: Bool = activeTab == tab
                    Button {
                        selection = tab
                    } label: {
                        VStack(spacing: 1) {
                            Image(systemName: tab.symbol)
                                .font(.system(size: 17, weight: highlighted ? .semibold : .regular))
                                .frame(height: 19)
                            Text(tab.title)
                                .font(.system(size: 10, weight: highlighted ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                // Drop tab labels immediately as collapse begins so 4 titles never overlap.
                                .opacity(collapsed ? 0 : 1)
                                .animation(.easeOut(duration: 0.10), value: collapsed)
                        }
                        .foregroundStyle(highlighted ? AppTheme.accentRed : Color.primary.opacity(0.72))
                        .scaleEffect(isDraggingTabBar && highlighted ? 1.07 : 1.0)
                        .animation(.spring(response: 0.20, dampingFraction: 0.78), value: highlighted)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.barHeight - 8)
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(tab.accessibilityID)
                }
            }
            .padding(.horizontal, inset)
        }
        .frame(height: Self.barHeight)
        .contentShape(shape)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if abs(width - tabBarWidth) > 0.5 { tabBarWidth = width }
        }
        .geometryGroup()
        .background {
            FloatingChromeSurface(shape: shape, reduceBlur: settings.reduceDynamicBlur)
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .local)
                .updating($tabBarDragActive) { _, state, _ in state = true }
                .onChanged { value in
                    guard !collapsed, tabBarWidth > inset * 2 else { return }
                    let innerX: CGFloat = min(max(value.location.x - inset, 0), trackWidth)
                    let idx: Int = min(max(Int(innerX / slotWidth), 0), count - 1)
                    let target: AppTab = tabs[idx]

                    if dragStartTab == nil {
                        let startInnerX: CGFloat = min(max(value.startLocation.x - inset, 0), trackWidth)
                        let startIdx: Int = min(max(Int(startInnerX / slotWidth), 0), count - 1)
                        dragStartTab = tabs[startIdx]
                    }

                    // Enter continuous Liquid Glass slide once horizontal travel exceeds tap jitter.
                    if !isDraggingTabBar {
                        let dx: CGFloat = abs(value.translation.width)
                        let dy: CGFloat = abs(value.translation.height)
                        guard dx >= 6 && dx >= dy else { return }
                        isDraggingTabBar = true
                        hoveredTab = target
                        dragTabX = innerX
                        if target != dragStartTab {
                            dragCrossedTab = true
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        return
                    }

                    dragTabX = innerX
                    if hoveredTab != target {
                        hoveredTab = target
                        dragCrossedTab = true
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
                .onEnded { value in
                    let wasDragging: Bool = isDraggingTabBar
                    let crossed: Bool = dragCrossedTab
                    let finalHover: AppTab? = hoveredTab
                    let innerX: CGFloat = min(max(value.location.x - inset, 0), trackWidth)
                    let endIdx: Int = min(max(Int(innerX / slotWidth), 0), count - 1)
                    let endTab: AppTab = tabs[endIdx]

                    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                        isDraggingTabBar = false
                        hoveredTab = nil
                    }
                    dragStartTab = nil
                    dragCrossedTab = false

                    if wasDragging {
                        // Commit tab switch only on finger release so intermediate tabs never reload.
                        let target: AppTab = finalHover ?? endTab
                        if target != selection {
                            selection = target
                        } else if !crossed {
                            selection = target
                        }
                    } else {
                        // Short tap with 2..6pt finger jitter: preserve normal tap & re-tap scroll-to-top.
                        let totalMove: CGFloat = hypot(value.translation.width, value.translation.height)
                        if totalMove < 16 {
                            selection = endTab
                        }
                    }
                }
        )
        .onChange(of: tabBarDragActive) { _, active in
            if !active && (isDraggingTabBar || dragStartTab != nil) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                    isDraggingTabBar = false
                    hoveredTab = nil
                }
                dragStartTab = nil
                dragCrossedTab = false
            }
        }
    }

    private func tabIndicatorPill(width: CGFloat, x: CGFloat) -> some View {
        let isDark: Bool = colorScheme == .dark
        let dragging: Bool = isDraggingTabBar
        let pillHeight: CGFloat = Self.barHeight - 8
        let glassGradient = LinearGradient(
            colors: [
                Color.white.opacity(isDark ? 0.32 : 0.65),
                Color.white.opacity(isDark ? 0.12 : 0.25),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        let restingFill: Color = AppTheme.accentRed.opacity(0.15)
        let rimColor: Color = Color.white.opacity(dragging ? (isDark ? 0.52 : 0.78) : (isDark ? 0.10 : 0.0))
        let rimWidth: CGFloat = dragging ? 1.0 : 0.5
        let scaleX: CGFloat = dragging ? 1.16 : 1.0
        let scaleY: CGFloat = dragging ? 1.18 : 1.0

        return Capsule(style: .continuous)
            .fill(dragging ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(restingFill))
            .overlay {
                if dragging {
                    Capsule(style: .continuous).fill(glassGradient)
                }
            }
            .overlay(Capsule(style: .continuous).strokeBorder(rimColor, lineWidth: rimWidth))
            .shadow(
                color: .black.opacity(dragging ? (isDark ? 0.42 : 0.22) : 0),
                radius: dragging ? 14 : 0,
                y: dragging ? 4 : 0
            )
            .frame(width: width, height: pillHeight)
            .scaleEffect(x: scaleX, y: scaleY, anchor: .center)
            .animation(.spring(response: 0.24, dampingFraction: 0.74), value: dragging)
            .offset(x: x)
            // Zero lag while sliding continuously with fingertip; spring snap on release.
            .animation(dragging ? nil : .spring(response: 0.32, dampingFraction: 0.78), value: x)
            .allowsHitTesting(false)
    }

    private var collapsedLeadingButton: some View {
        let iconTab: AppTab = selection == .explore ? .home : selection
        let tint: Color = selection == .explore ? Color.primary : AppTheme.accentRed
        return Button {
            Haptics.shared.play(.select)
            bottomChrome.expand()
        } label: {
            Image(systemName: iconTab.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: Self.compactHeight, height: Self.compactHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background {
            FloatingChromeSurface(shape: Circle(), reduceBlur: settings.reduceDynamicBlur)
        }
        .accessibilityLabel(iconTab.title)
        .accessibilityIdentifier("tab.collapsedLeading")
    }

    private var collapsedSearchButton: some View {
        let isSearch = selection == .explore
        return Button {
            Haptics.shared.play(.select)
            selection = .explore
            bottomChrome.expand()
        } label: {
            Image(systemName: AppSymbol.search)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isSearch ? AppTheme.accentRed : Color.primary)
                .frame(width: Self.compactHeight, height: Self.compactHeight)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background {
            FloatingChromeSurface(shape: Circle(), reduceBlur: settings.reduceDynamicBlur)
        }
        .accessibilityLabel(AppTab.explore.title)
        .accessibilityIdentifier("tab.collapsedSearch")
    }
}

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
        case .charts:
            ChartsScreen()
        case .chartDetail(let chart):
            ChartDetailScreen(chart: chart)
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
        case .artistShelf(let artistBrowseId, let shelf, let artworkUrl):
            ArtistShelfRouteScreen(artistBrowseId: artistBrowseId, shelf: shelf, artworkUrl: artworkUrl)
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
