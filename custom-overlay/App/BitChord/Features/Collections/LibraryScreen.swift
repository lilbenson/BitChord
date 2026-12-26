import BitChordCore
import Combine
import Downloads
import InnerTube
import PlaybackQueue
import Replay
import SwiftUI
import UIKit

/// The Library tab (ports ui/screens/LibraryScreen.kt, placed the way MainActivity.kt places it).
///
/// Top to bottom: the page title; Recently Played (history cards, hidden signed out or with no
/// history) and Pinned Playlists (pin order, at most six, not repeated in the Playlists shelf
/// below); Replay — its headline cards once there is
/// listening to show, a single banner before that; the On device shelf (Downloads, Local music,
/// WebDAV, SMB, then every playlist downloaded whole); and then, signed out, the sign-in prompt —
/// or, signed in, the account's shelves: Playlists (always drawn, led by the New playlist tile,
/// pinned playlists first — Liked Music is one of its cards), Albums, Artists, Subscriptions… Each
/// row stops at five cards with "Show all" opening the rest as a grid. Holding a card opens its
/// menu; pull to refresh fetches the feed again. The History button, the download manager and the
/// account photo are the shared top bar's (Features/Account).
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    @Environment(\.scenePhase) private var phase
    @State private var replayRevision = 0
    private var activeReplayRevision: Int? {
        phase == .active && model.router.selectedTab == .library ? replayRevision : nil
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        ScrollViewReader { scrollProxy in
            ScrollView {
                // Use eager `VStack` for the ~7 top-level sections: `LazyVStack` caches stale
                // section heights when playlists are created/pinned, leaving large vertical gaps
                // above Replay and overflowing cards below the floating Tab Bar.
                VStack(alignment: .leading, spacing: 0) {
                    ScrollingTabHeading(title: L10n.library).id("library.top")
                    recentlyPlayedSection(store: store)
                    pinnedPlaylistsSection(store: store)
                    ReplayEntry(cards: store.replayCards, holder: store.service.accountName,
                                memberSince: store.replayMemberSince) { _ in
                        // Android opens Replay at the tapped card's chart (the banner: the intro). The
                        // shell's route carries no landing page yet — requested change in the
                        // Collections report: `.replay(landing: page)`.
                        model.router.open(.replay)
                    }
                    .padding(.bottom, 16)
                    if !store.service.isSignedIn {
                        MessageState(message: L10n.librarySignInDescription, actionLabel: L10n.signIn) {
                            model.router.present(.googleSignIn)
                        }
                    } else {
                        switch store.library {
                        case .loading:
                            ForEach(0..<3, id: \.self) { _ in ShelfSkeleton().padding(.bottom, 26) }
                        case .error(let message):
                            MessageState(message: message, actionLabel: L10n.retry) {
                                Task { await store.loadLibrary() }
                            }
                        case .success(let page):
                            accountShelves(page)
                        }
                    }
                    // Placed after Subscriptions so Playlists, Albums, Artists, and Subscriptions
                    // lead the Library ahead of local / On Device storage.
                    let onDevice = LibraryShelves.onDevice(settings: settings, downloadedPlaylists: store.service.downloadedPlaylists)
                    LibraryGridShelf(shelf: onDevice, onOpen: open, onLongPress: longPress) {
                        showAll(onDevice)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .softTopScrollEdge()
            .tabScrollBottomClearance()
            .onChange(of: model.router.scrollToTopTrigger[.library]) { _, _ in
                withAnimation(.easeInOut(duration: 0.35)) {
                    scrollProxy.scrollTo("library.top", anchor: .top)
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            async let replay: Void = store.loadReplay()
            if store.service.isSignedIn {
                await store.refreshLibrary()
                await store.loadHistory(force: true)
                await store.loadPlaylistsIfNeeded()
            }
            await replay
        }
        .task(id: store.service.listenerKey) {
            await store.loadLibraryIfNeeded()
            await store.libraryShown()
        }
        .onReceive(NotificationCenter.default.publisher(for: ReplayListeningStats.minuteBoundary)
            .receive(on: DispatchQueue.main)) { notification in
            guard let stats = notification.object as? ReplayListeningStats,
                  stats === model.replayStats else { return }
            replayRevision &+= 1
        }
        .task(id: activeReplayRevision) {
            guard phase == .active, model.router.selectedTab == .library else { return }
            // Let the recorder finish its own periodic flush before reading the year.
            if replayRevision != 0 { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled else { return }
            await store.loadReplay()
        }
        .task(id: store.service.listenerKey) {
            if store.service.isSignedIn {
                await store.loadHistory()
                await store.loadPlaylistsIfNeeded()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.library")
    }

    @ViewBuilder
    private func accountShelves(_ page: LibraryPage) -> some View {
        let pinned = settings.pinnedPlaylists
        let playlistsTitle = YTMusicRepository.playlistsShelfTitle
        // A fresh account has no Playlists shelf at all — and is the one most in need of the tile
        // that makes one, so the row is drawn either way.
        if !page.shelves.contains(where: { $0.title == playlistsTitle }) {
            let empty = HomeShelf(title: playlistsTitle, items: [])
            playlistShelf(empty, pinned: pinned)
        }
        ForEach(Array(page.shelves.enumerated()), id: \.element.title) { _, shelf in
            if shelf.title == playlistsTitle {
                // Pinned playlists live in their own section at the top, not repeated here.
                let unpinned = HomeShelf(
                    title: shelf.title,
                    items: shelf.items.filter { item in !(item.browseId.map(pinned.contains) ?? false) },
                    subtitle: shelf.subtitle, moreBrowseId: shelf.moreBrowseId, moreParams: shelf.moreParams
                )
                playlistShelf(unpinned, pinned: pinned)
            } else {
                LibraryGridShelf(shelf: shelf, onOpen: open, onLongPress: longPress) { showAll(shelf) }
            }
        }
    }

    /// The one shelf that can be written to: it leads with the tile that creates a playlist, and
    /// its cards take a song dragged from Recently Played.
    private func playlistShelf(_ shelf: HomeShelf, pinned: [String]) -> some View {
        var view = LibraryGridShelf(shelf: shelf, pinned: pinned, onOpen: open, onLongPress: longPress, leading: {
            NewShelfCard(label: L10n.newPlaylist, subtitle: L10n.savedToYoutubeMusic) {
                model.router.present(.playlistPicker([]))
            }
        }, onShowAll: { showAll(shelf) })
        view.onDropSong = { item, song in dropSong(song, onto: item) }
        return view
    }

    // MARK: - Recently played & pinned (custom sections at the top)

    /// Recently played first: the account's listening history as sideways cards. Hydrates from
    /// persistent local cache on frame 0 and reserves the same height while loading so Pinned
    /// Playlists below never jumps when the background refresh lands.
    @ViewBuilder
    private func recentlyPlayedSection(store: CollectionsStore) -> some View {
        let title = LanguageBundle.isTraditionalChinese ? "最近播放" : "Recently Played"
        if store.service.isSignedIn {
            let live = model.liveRecents.forListener(store.service.listenerKey)
            let recent = mergedRecents(live, store.history.value ?? [])
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    CollectionsSectionHeader(title: title) {
                        model.router.open(.history)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                            ForEach(Array(recent.enumerated()), id: \.element.videoId) { index, song in
                                RecentlyPlayedCard(song: song)
                                    .onTapGesture {
                                        Haptics.shared.play(.tap)
                                        model.player.play(recent, startAt: index,
                                                          source: QueueSource(title: L10n.history, type: .history))
                                    }
                                    .draggable(SongDragPayload(song: song))
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityIdentifier("libraryRecentlyPlayedCard")
                            }
                        }
                        .padding(.horizontal, CollectionsMetrics.gutter)
                        .padding(.vertical, 2)
                        .animation(.easeOut(duration: 0.22), value: recent.first?.videoId)
                    }
                }
                .padding(.bottom, 26)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("libraryRecentlyPlayed")
            } else if case .loading = store.history {
                // Reserve matching fixed height on first-ever launch before cache exists so the
                // sections beneath never shift downward when history finishes loading.
                VStack(alignment: .leading, spacing: 0) {
                    CollectionsSectionHeader(title: title) {
                        model.router.open(.history)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                            ForEach(0..<4, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 0) {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(.secondarySystemFill))
                                        .frame(width: CollectionsMetrics.shelfCardWidth, height: CollectionsMetrics.shelfCardWidth)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color(.secondarySystemFill))
                                        .frame(width: CollectionsMetrics.shelfCardWidth * 0.78, height: 14)
                                        .padding(.top, 10)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color(.tertiarySystemFill))
                                        .frame(width: CollectionsMetrics.shelfCardWidth * 0.52, height: 12)
                                        .padding(.top, 4)
                                }
                                .frame(width: CollectionsMetrics.shelfCardWidth)
                            }
                        }
                        .padding(.horizontal, CollectionsMetrics.gutter)
                    }
                    .disabled(true)
                }
                .padding(.bottom, 26)
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
            }
        }
    }

    private func mergedRecents(_ live: [Song], _ history: [Song]) -> [Song] {
        var seen = Set<String>()
        return Array((live + Array(history.prefix(24))).filter { seen.insert($0.videoId).inserted }.prefix(12))
    }

    /// Pinned playlists in their own section, in pin order (at most six), right after Recently
    /// Played. The cards are also drop targets for a dragged song.
    @ViewBuilder
    private func pinnedPlaylistsSection(store: CollectionsStore) -> some View {
        let items = store.service.isSignedIn ? pinnedShelfItems(store: store) : []
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                CollectionsSectionHeader(title: LanguageBundle.isTraditionalChinese ? "已釘選的播放清單" : "Pinned Playlists")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                        ForEach(items, id: \.libraryStableId) { item in
                            LibraryShelfCard(item: item, isPinned: true)
                                .modifier(PlaylistDropModifier(item: item) { item, song in
                                    dropSong(song, onto: item)
                                })
                                .onTapGesture { open(item) }
                                .onLongPressGesture(minimumDuration: 0.4) { longPress(item) }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier("libraryPinnedCard")
                        }
                    }
                    .padding(.horizontal, CollectionsMetrics.gutter)
                    .padding(.vertical, 2)
                }
            }
            .padding(.bottom, 26)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("libraryPinnedPlaylists")
        }
    }

    /// The pinned playlists as cards, in pin order: shelf data where the library page has it,
    /// the account's own playlist list as the fallback for pins the shelf doesn't carry.
    private func pinnedShelfItems(store: CollectionsStore) -> [ShelfItem] {
        var byId: [String: ShelfItem] = [:]
        if case .success(let page) = store.library {
            for shelf in page.shelves {
                for item in shelf.items {
                    if let browseId = item.browseId, byId[browseId] == nil { byId[browseId] = item }
                }
            }
        }
        for playlist in store.playlists where byId[playlist.browseId] == nil {
            byId[playlist.browseId] = ShelfItem(title: playlist.title, subtitle: playlist.subtitle,
                                                thumbnailUrl: playlist.thumbnailUrl, videoId: nil,
                                                browseId: playlist.browseId)
        }
        return settings.pinnedPlaylists.compactMap { byId[$0] }
    }

    /// A song dropped on a playlist card is appended to that playlist. Only the account's own
    /// playlists can be written to; the add path itself refuses duplicates.
    private func dropSong(_ song: Song, onto item: ShelfItem) -> Bool {
        guard let browseId = item.browseId,
              let playlist = store.playlists.first(where: { $0.browseId == browseId }) else {
            store.notify(LanguageBundle.isTraditionalChinese ? "只能加入至你自己建立的播放清單" : "Only your own playlists can be added to", AppSymbol.error)
            return false
        }
        Haptics.shared.play(.select)
        Task {
            switch await store.addToPlaylist(playlist, songs: [song]) {
            case true?: store.notify(L10n.songAlreadyInPlaylist, AppSymbol.check)
            case false?: store.notify(L10n.songAddedToPlaylist, AppSymbol.playlistAdd)
            case nil: store.notify(L10n.failed, AppSymbol.error)
            }
        }
        return true
    }

    private func open(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem() else { return }
        model.router.open(AppRoute.browse(browse.browseId, seed: browse))
    }

    /// Holding a card (MainActivity's `onBrowseLongPress`): the album or playlist menu. An artist is a
    /// selection of work rather than a running order, so holding one does nothing.
    private func longPress(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem(), browse.type != .artist, browse.browseId != LocalBrowseID.offlineBackup else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(browse))
    }

    private func showAll(_ shelf: HomeShelf) {
        model.router.open(.libraryShowAll(browseId: LibraryShelves.key(for: shelf), title: localizedLibraryShelfTitle(shelf.title)))
    }
}

/// Where the Library's shelves come from, shared with the "Show all" page.
enum LibraryShelves {
    /// "Show all" keys for the Library's own shelves; anything else a Show all page is handed is a
    /// real browse id (a Home shelf's "more").
    static let keyPrefix = "library:shelf:"

    static func key(for shelf: HomeShelf) -> String { keyPrefix + shelf.title }

    /// The On device shelf (LibraryScreen.kt): the two device folders, the two network shares
    /// (saying whether they are set up), then each playlist downloaded whole — billed with the
    /// credit it was downloaded with, which is also what its page reads its header from.
    @MainActor
    static func onDevice(settings: AppSettings, downloadedPlaylists: [SavedCollection]) -> HomeShelf {
        let remotes: [ShelfItem] = [
            ShelfItem(title: L10n.webdav, subtitle: settings.webdavUrl.isEmpty ? L10n.webdavNotConfigured : L10n.webdavSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.webDAV),
            ShelfItem(title: L10n.smb, subtitle: settings.smbHost.isEmpty || settings.smbShare.isEmpty ? L10n.smbNotConfigured : L10n.smbSubtitle,
                      thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.smb),
        ]
        let playlists = downloadedPlaylists.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
        return HomeShelf(title: L10n.onDevice, items: [
            ShelfItem(title: L10n.downloads, subtitle: L10n.downloadedSongs, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.downloads),
            ShelfItem(title: L10n.localMusic, subtitle: L10n.audioFilesOnDevice, thumbnailUrl: nil, videoId: nil, browseId: LocalBrowseID.all),
            ShelfItem(title: DownloadsText.offlineBackup, subtitle: DownloadsText.offlineBackupSubtitle, thumbnailUrl: nil, videoId: nil,
                      browseId: LocalBrowseID.offlineBackup),
        ] + remotes + playlists)
    }
}

/// A Library shelf (LibraryScreen.kt's LibraryGridShelf): the heading with "Show all" when more
/// than five slots' worth is there, and a sideways row of at most five cards — a leading card
/// counting against the cap.
struct LibraryGridShelf<Leading: View>: View {
    let shelf: HomeShelf
    var pinned: [String] = []
    /// Set on the Playlists shelf: a song dragged onto a card is appended to that playlist.
    var onDropSong: ((ShelfItem, Song) -> Bool)?
    let onOpen: (ShelfItem) -> Void
    let onLongPress: (ShelfItem) -> Void
    let leading: Leading?
    let onShowAll: () -> Void

    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         @ViewBuilder leading: () -> Leading, onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.leading = leading()
        self.onShowAll = onShowAll
    }

    var body: some View {
        let row = shelf.libraryRow(hasLeadingCard: leading != nil)
        VStack(alignment: .leading, spacing: 0) {
            CollectionsSectionHeader(title: localizedLibraryShelfTitle(shelf.title), subtitle: shelf.subtitle,
                                     onShowAll: row.showsShowAll ? onShowAll : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                    if let leading { leading }
                    ForEach(row.items, id: \.libraryStableId) { item in
                        LibraryShelfCard(item: item, isPinned: item.browseId.map(pinned.contains) ?? false)
                            .modifier(PlaylistDropModifier(item: item, onDropSong: onDropSong))
                            .onTapGesture { onOpen(item) }
                            .onLongPressGesture(minimumDuration: 0.4) { onLongPress(item) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("libraryCard")
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 2)
            }
        }
        .padding(.bottom, 26)
        // A container, so the heading's Show all and the cards keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryShelf")
    }
}

extension LibraryGridShelf where Leading == EmptyView {
    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.leading = nil
        self.onShowAll = onShowAll
    }
}

/// A recently played track as a fixed-height card whose cover width adapts to the actual image's
/// natural aspect ratio (1:1 albums stay square, portrait albums scale narrowly with zero stretch
/// or gray ghost bars, and 16:9 / de-letterboxed 4:3 MVs expand horizontally without cropping faces).
private struct RecentlyPlayedCard: View {
    let song: Song

    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        let preferMusicOnly = settings?.preferMusicOnly ?? false
        if preferMusicOnly && song.needsOfficialAudioLookup {
            ProgressiveRecentlyPlayedCard(
                song: song,
                slot: AudioVersionMatchCache.shared.slot(for: song.videoId),
                repository: app?.repository
            )
        } else {
            AdaptiveRecentlyPlayedCard(song: song)
        }
    }
}

private struct ProgressiveRecentlyPlayedCard: View {
    let song: Song
    let slot: TrackAudioMatchSlot
    let repository: YTMusicRepository?

    var body: some View {
        let displayed = slot.resolvedSong ?? song
        AdaptiveRecentlyPlayedCard(song: displayed)
            .animation(.easeInOut(duration: 0.25), value: displayed.videoId)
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

private struct AdaptiveRecentlyPlayedCard: View {
    let song: Song

    private static let coverHeight: CGFloat = 148
    private static let minCoverWidth: CGFloat = 84
    private static let maxCoverWidth: CGFloat = 264
    private static let minCardWidth: CGFloat = 112
    private static let cornerRadius: CGFloat = 12

    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    private var activeURL: URL? {
        Artwork.uncropped(song.thumbnailUrl, maxPixels: ArtworkSize.card, fallbackVideoId: song.videoId)
            .flatMap(URL.init(string:))
    }

    private func currentImage(for resolvedURL: URL?) -> UIImage? {
        if let loadedImage, loadedURL == resolvedURL { return loadedImage }
        guard let resolvedURL else { return nil }
        if let hit = ArtworkImageCache.shared.memoryImage(for: resolvedURL, pixels: ArtworkSize.card) {
            return hit
        }
        for fallback in Artwork.youtubeFallbackURLs(for: resolvedURL) {
            if let hit = ArtworkImageCache.shared.memoryImage(for: fallback, pixels: ArtworkSize.card) {
                return hit
            }
        }
        return nil
    }

    private func layoutMetrics(for image: UIImage?, url: URL?) -> (coverWidth: CGFloat, isBarred4x3: Bool) {
        let h = Self.coverHeight
        guard let image, image.size.width > 0, image.size.height > 0 else {
            let estimatedRatio: CGFloat = song.isWidescreenMVCover ? (16.0 / 9.0) : 1.0
            let estimatedWidth = min(max((h * estimatedRatio).rounded(), Self.minCoverWidth), Self.maxCoverWidth)
            return (estimatedWidth, false)
        }
        let isBarred4x3 = Artwork.isLetterboxedYouTube4x3(
            width: Double(image.size.width),
            height: Double(image.size.height),
            urlString: url?.absoluteString ?? song.thumbnailUrl
        )
        let ratio: CGFloat = isBarred4x3 ? (16.0 / 9.0) : (image.size.width / image.size.height)
        if (0.93...1.07).contains(ratio) {
            return (h, false)
        }
        let width = min(max((h * ratio).rounded(), Self.minCoverWidth), Self.maxCoverWidth)
        return (width, isBarred4x3)
    }

    var body: some View {
        let resolvedURL = activeURL
        let shown = currentImage(for: resolvedURL)
        let metrics = layoutMetrics(for: shown, url: resolvedURL)
        let coverWidth = metrics.coverWidth
        let cardWidth = max(coverWidth, Self.minCardWidth)
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let shown {
                    if metrics.isBarred4x3 {
                        Image(uiImage: shown)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: coverWidth, height: Self.coverHeight)
                            .clipped()
                            .clipShape(shape)
                            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                    } else {
                        Image(uiImage: shown)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(shape)
                            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                            .frame(width: coverWidth, height: Self.coverHeight, alignment: .leading)
                    }
                } else {
                    shape
                        .fill(Color(.secondarySystemFill))
                        .frame(width: coverWidth, height: Self.coverHeight)
                        .overlay {
                            Image(systemName: AppSymbol.musicNote)
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                }
            }
            .frame(width: coverWidth, height: Self.coverHeight, alignment: .leading)

            Text(song.title)
                .font(CollectionsType.title)
                .lineLimit(1)
                .padding(.top, 10)
            Text(song.artist)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task(id: resolvedURL) {
            guard let resolvedURL else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if loadedURL == resolvedURL, loadedImage != nil { return }
            var fetched = await ArtworkImageCache.shared.image(for: resolvedURL, pixels: ArtworkSize.card)
            if fetched == nil, !Task.isCancelled {
                for fallback in Artwork.youtubeFallbackURLs(for: resolvedURL) {
                    if let hit = await ArtworkImageCache.shared.image(for: fallback, pixels: ArtworkSize.card) {
                        fetched = hit
                        break
                    }
                }
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                loadedImage = fetched
                loadedURL = resolvedURL
            }
        }
    }
}

/// Makes a playlist card a drop target for a dragged song, outlined while targeted. A nil
/// handler (every non-playlist shelf) leaves the card untouched.
struct PlaylistDropModifier: ViewModifier {
    let item: ShelfItem
    let onDropSong: ((ShelfItem, Song) -> Bool)?
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let onDropSong {
            content
                .overlay {
                    if targeted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .dropDestination(for: SongDragPayload.self) { payloads, _ in
                    guard let payload = payloads.first else { return false }
                    return onDropSong(item, payload.song)
                } isTargeted: { targeted = $0 }
        } else {
            content
        }
    }
}

private extension ShelfItem {
    var libraryStableId: String {
        if let browseId, !browseId.isEmpty { return "b:\(browseId)" }
        if let videoId, !videoId.isEmpty { return "v:\(videoId)" }
        return "t:\(title)|\(subtitle)"
    }
}
