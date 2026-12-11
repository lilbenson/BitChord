import BitChordCore
import Downloads
import InnerTube
import PlaybackQueue
import Replay
import SwiftUI

/// The Library tab (ports ui/screens/LibraryScreen.kt, placed the way MainActivity.kt places it).
///
/// Top to bottom, as on Android: the page title; Replay — its headline cards once there is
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

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                recentlyPlayedSection(store: store)
                pinnedPlaylistsSection(store: store)
                ReplayEntry(cards: store.replayCards, holder: store.service.accountName,
                            memberSince: store.replayMemberSince) { _ in
                    model.router.open(.replay)
                }
                LibraryOnDeviceList(
                    settings: settings,
                    onOpenRoute: { model.router.open($0) }
                )
                .padding(.bottom, 18)
                if !store.service.downloadedPlaylists.isEmpty {
                    let downloadedShelf = LibraryShelves.downloadedPlaylists(store.service.downloadedPlaylists)
                    LibraryGridShelf(shelf: downloadedShelf, onOpen: open, onLongPress: longPress) {
                        showAll(downloadedShelf)
                    }
                }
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
            }
        }
        .softTopScrollEdge()
        .collectionsListBottomInset()
        .navigationTitle(L10n.library)
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            async let replay: Void = store.loadReplay()
            if store.service.isSignedIn {
                await store.refreshLibrary()
                await store.loadHistory()
                await store.loadPlaylistsIfNeeded()
            }
            await replay
        }
        .task(id: store.service.listenerKey) {
            await store.loadLibraryIfNeeded()
            await store.libraryShown()
        }
        .task { await store.loadReplay() }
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

    /// The one shelf that can be written to: puts the tile that creates a playlist at the end.
    private func playlistShelf(_ shelf: HomeShelf, pinned: [String]) -> some View {
        var view = LibraryGridShelf(shelf: shelf, pinned: pinned, onOpen: open, onLongPress: longPress, trailing: {
            NewShelfCard(label: L10n.newPlaylist, subtitle: L10n.savedToYoutubeMusic) {
                model.router.present(.playlistPicker([]))
            }
        }, onShowAll: { showAll(shelf) })
        view.onDropSong = { item, song in dropSong(song, onto: item) }
        return view
    }

    // MARK: - Recently played & pinned (custom sections at the top)

    /// Recently played first: the account's listening history as sideways cards. Tap plays the
    /// history from that track; long-press lifts the card so it can be dropped on a playlist
    /// card below (the song menu for these tracks lives on the History page — a hold cannot be
    /// both a menu and a drag lift). Hidden signed out or with no history.
    @ViewBuilder
    private func recentlyPlayedSection(store: CollectionsStore) -> some View {
        if store.service.isSignedIn, case .success(let songs) = store.history, !songs.isEmpty {
            let recent = Array(songs.prefix(12))
            VStack(alignment: .leading, spacing: 0) {
                CollectionsSectionHeader(title: "Recently Played") {
                    model.router.open(.history)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                        ForEach(Array(recent.enumerated()), id: \.offset) { index, song in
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
                }
                .scrollClipDisabled()
            }
            .padding(.bottom, 26)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("libraryRecentlyPlayed")
        }
    }

    /// Pinned playlists in their own section, in pin order (at most six). The cards are also
    /// drop targets for a dragged song.
    @ViewBuilder
    private func pinnedPlaylistsSection(store: CollectionsStore) -> some View {
        let items = pinnedShelfItems(store: store)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                CollectionsSectionHeader(title: "Pinned Playlists")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            LibraryShelfCard(item: item, isPinned: true)
                                .heldContextTrigger(
                                    enabled: item.hasCardMenu,
                                    onTap: { open(item) },
                                    onHold: { longPress(item) }
                                )
                                .modifier(PlaylistDropModifier(item: item) { item, song in
                                    dropSong(song, onto: item)
                                })
                                .accessibilityAddTraits(.isButton)
                                .accessibilityIdentifier("libraryPinnedCard")
                        }
                    }
                    .padding(.horizontal, CollectionsMetrics.gutter)
                }
                .scrollClipDisabled()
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
            store.notify("Only your own playlists can be added to", AppSymbol.error)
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
        Haptics.shared.play(.select)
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

    static func downloadedPlaylists(_ downloadedPlaylists: [SavedCollection]) -> HomeShelf {
        let playlists = downloadedPlaylists.map { playlist in
            ShelfItem(title: playlist.title, subtitle: playlist.subtitle.isEmpty ? L10n.downloadedPlaylist : playlist.subtitle,
                      thumbnailUrl: playlist.thumbnailUrl, videoId: nil, browseId: LocalBrowseID.playlistPrefix + playlist.id)
        }
        return HomeShelf(title: L10n.downloadedPlaylist, items: playlists)
    }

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
/// than five slots' worth is there, and a sideways row of at most five cards — a trailing card
/// counting against the cap.
struct LibraryGridShelf<Trailing: View>: View {
    let shelf: HomeShelf
    var pinned: [String] = []
    /// Set on the Playlists shelf: a song dragged onto a card is appended to that playlist.
    var onDropSong: ((ShelfItem, Song) -> Bool)?
    let onOpen: (ShelfItem) -> Void
    let onLongPress: (ShelfItem) -> Void
    let trailing: Trailing?
    let onShowAll: () -> Void

    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         @ViewBuilder trailing: () -> Trailing, onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.trailing = trailing()
        self.onShowAll = onShowAll
    }

    var body: some View {
        let row = shelf.libraryRow(hasLeadingCard: trailing != nil)
        VStack(alignment: .leading, spacing: 0) {
            CollectionsSectionHeader(title: localizedLibraryShelfTitle(shelf.title), subtitle: shelf.subtitle,
                                     onShowAll: row.showsShowAll ? onShowAll : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: CollectionsMetrics.gridSpacing) {
                    ForEach(Array(row.items.enumerated()), id: \.offset) { _, item in
                        LibraryShelfCard(item: item, isPinned: item.browseId.map(pinned.contains) ?? false)
                            .modifier(PlaylistDropModifier(item: item, onDropSong: onDropSong))
                            .heldContextTrigger(
                                enabled: item.hasCardMenu && item.browseId != LocalBrowseID.offlineBackup,
                                onTap: { onOpen(item) },
                                onHold: { onLongPress(item) }
                            )
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier("libraryCard")
                    }
                    if let trailing { trailing }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, 26)
        // A container, so the heading's Show all and the cards keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryShelf")
    }
}

extension LibraryGridShelf where Trailing == EmptyView {
    init(shelf: HomeShelf, pinned: [String] = [], onOpen: @escaping (ShelfItem) -> Void, onLongPress: @escaping (ShelfItem) -> Void,
         onShowAll: @escaping () -> Void) {
        self.shelf = shelf
        self.pinned = pinned
        self.onOpen = onOpen
        self.onLongPress = onLongPress
        self.trailing = nil
        self.onShowAll = onShowAll
    }
}

/// Clean Apple Music / Android-style Library rows for Downloads, Local Music, and configured network shares.
private struct LibraryOnDeviceList: View {
    let settings: AppSettings
    let onOpenRoute: (AppRoute) -> Void

    private struct RowItem: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let route: AppRoute
    }

    private var rows: [RowItem] {
        var list: [RowItem] = [
            RowItem(id: "downloads", symbol: "arrow.down.to.line", title: L10n.downloads, route: .downloads),
            RowItem(id: "localMusic", symbol: "folder.fill", title: L10n.localMusic, route: .localMusic),
        ]
        if settings.showCacheFolder {
            list.append(RowItem(id: "cachedSongs", symbol: "internaldrive.fill", title: DownloadsText.offlineBackup, route: .offlineBackup))
        }
        if !settings.webdavUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            list.append(RowItem(id: "webdav", symbol: "server.rack", title: L10n.webdav, route: .networkLibrary(.webDAV)))
        }
        if !settings.smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !settings.smbShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            list.append(RowItem(id: "smb", symbol: "externaldrive.fill", title: L10n.smb, route: .networkLibrary(.smb)))
        }
        return list
    }

    var body: some View {
        let items = rows
        VStack(spacing: 0) {
            ForEach(items) { row in
                Button {
                    Haptics.shared.play(.tap)
                    onOpenRoute(row.route)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: row.symbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 26, alignment: .center)
                        Text(row.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, CollectionsMetrics.gutter)
                    .frame(minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library.row.\(row.id)")
                if row.id != items.last?.id {
                    Divider()
                        .padding(.leading, CollectionsMetrics.gutter + 40)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.onDeviceRows")
    }
}

/// A recently played track as a shelf-sized card.
private struct RecentlyPlayedCard: View {
    let song: Song

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { proxy in
                ArtworkImage(song.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 0)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            }
            .background(Color(.secondarySystemFill))
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
            Text(song.title)
                .font(CollectionsType.title)
                .lineLimit(1)
                .padding(.top, 10)
            Text(song.artist)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: CollectionsMetrics.shelfCardWidth)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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
