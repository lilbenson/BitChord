import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import Replay

// Ports the parts of ui/MainViewModel.kt the Collections screens stand on: the library feed and its
// refresh rules, the account's playlists and who owns them, the album/artist/playlist pages that are
// open (so an edit made from a sheet shows on the page behind it), listening history, and every
// playlist, library and rating write — each optimistic where Android's is, and rolled back where
// Android rolls back.

/// How a batch of adds went, per playlist (MainViewModel's `AddOutcome` counts).
struct PlaylistAddSummary: Equatable {
    var added = 0
    var alreadyThere = 0
    var failed = 0
}

@MainActor
@Observable
final class CollectionsStore {
    @ObservationIgnored let service: CollectionsService
    @ObservationIgnored let likeState: LikeState
    /// Shows a one-line confirmation above the mini player (Android's queue-notice toast).
    @ObservationIgnored var notify: (String, String?) -> Void = { _, _ in }
    /// Hands a batch to the download queue (MainActivity's `startDownload`).
    @ObservationIgnored var enqueueDownloads: ([Song], DownloadTarget?) -> Void = { _, _ in }
    /// Takes a deleted playlist's page off every tab's stack.
    @ObservationIgnored var closePages: (String) -> Void = { _ in }

    init(service: CollectionsService, likeState: LikeState) {
        self.service = service
        self.likeState = likeState
        restoreCachedHistoryIfNeeded()
        restoreCachedHomePlaylistsIfNeeded()
    }

    // MARK: - Registry

    /// Each store beside the model it was made for, held weakly: an identifier is only an address,
    /// and a model made where a released one used to live must not inherit its store (whose service
    /// reaches back into that model unowned).
    private struct Entry {
        weak var model: AppModel?
        let store: CollectionsStore
    }

    @ObservationIgnored private static var stores: [ObjectIdentifier: Entry] = [:]

    /// The store for the running app. One per AppModel, made on first use and wired to its player,
    /// router and downloads.
    static func shared(for model: AppModel) -> CollectionsStore {
        let key = ObjectIdentifier(model)
        if let entry = stores[key], entry.model === model { return entry.store }
        stores = stores.filter { $0.value.model != nil }
        let live = LiveCollectionsService(repository: model.repository, accounts: model.accounts,
                                          downloadLibrary: { [unowned model] in model.downloadLibrary },
                                          downloads: { [unowned model] in model.downloads },
                                          replayStats: { [unowned model] in model.replayStats },
                                          canvas: { [unowned model] in model.canvas })
        var service: CollectionsService = live
        #if DEBUG
        if CollectionsDemoService.isRequested { service = CollectionsDemoService(live: live, repository: model.repository) }
        #endif
        let store = CollectionsStore(service: service, likeState: model.likeState)
        store.notify = { [weak model] message, symbol in model?.player.notice = QueueNotice(message: message, symbol: symbol) }
        // The store itself is weak here: a closure held by the store that captured the store back
        // would outlive every model.
        store.enqueueDownloads = { [weak model, weak store] songs, target in
            guard let model, let store else { return }
            // The queue reports its own progress (the top bar's download button, the manager
            // sheet, each row's badge); the outcome is only what those already show. What they
            // can't show is the hold or batch the tap needs said once, above the mini player
            // (MainActivity's `startDownload` toasts), through the store's own notice seam.
            // The queue this tap lands in is read before it: a hold it's in is the tap's story.
            let holding = model.downloads.isWaitingForWiFi
            let outcome = model.downloads.download(songs, as: target)
            if let line = DownloadNotice.make(for: outcome, requested: songs.count, queueHoldingForWiFi: holding) {
                store.notify(line.message, line.symbol)
            }
        }
        store.playbackHandoffBusy = { [weak model] in
            model?.player.engine.isSwappingCurrent == true
        }
        store.closePages = { [weak model] browseId in
            guard let router = model?.router else { return }
            for tab in AppTab.allCases {
                let path = router.path(for: tab)
                let kept = path.filter { $0.browseId != browseId }
                if kept.count != path.count { router.setPath(kept, for: tab) }
            }
        }
        stores[key] = Entry(model: model, store: store)
        return store
    }

    /// Puts `store` in place for `model` (tests and the screenshot fixtures).
    static func install(_ store: CollectionsStore, for model: AppModel) {
        stores[ObjectIdentifier(model)] = Entry(model: model, store: store)
    }

    // MARK: - Library

    private(set) var library: LoadState<LibraryPage> = .loading
    private(set) var libraryRefreshing = false
    /// Whose library `library` is; a different listener's must be fetched again.
    @ObservationIgnored private var libraryListener: String?
    @ObservationIgnored private var libraryFetched = false
    /// Android's `listenerCache` (MainViewModel.kt): the page each listener had when we left them,
    /// keyed by `listenerKey` (`accountId:profileId`), so switching back paints at once while the
    /// refresh runs behind it. Cleared on sign-out; `libraryListener` is the key, so
    /// one listener's page is never filed under another's.
    @ObservationIgnored private var librarySnapshots: [String: LibraryPage] = [:]
    /// Set by every write; acted on when the tab is next shown, because rearranging a page under
    /// whoever is reading it is worse than showing it a moment out of date.
    var libraryStale = false

    /// Request emitted by ``SongActionsSheet`` ("調整歌曲位置") to exit any active search on the
    /// open playlist page, scroll to the track's true position, and launch focused reorder mode.
    struct ReorderFocusRequest: Equatable {
        let browseId: String
        let song: Song
        let token: UUID = UUID()
    }
    var pendingReorderFocus: ReorderFocusRequest?
    /// One store-owned load per page. A SwiftUI screen disappearing must not cancel a playlist's
    /// pagination, and a failed continuation must never turn its cached prefix into a complete list.
    private struct PageLoad {
        let id: UUID
        let listener: String?
        let task: Task<Void, Never>
    }
    @ObservationIgnored private var pageLoads: [String: PageLoad] = [:]
    @ObservationIgnored private var pageListeners: [String: String] = [:]
    @ObservationIgnored private var pageResumeTokens: [String: String] = [:]
    @ObservationIgnored private var pageExpectedCounts: [String: Int] = [:]
    // A stale header (e.g. one unavailable track) can outlive two identical terminal
    // reads. Keep the retry warning, but allow anchored moves on those verified entries.
    @ObservationIgnored private var terminalShort: Set<String> = []
    @ObservationIgnored private var verifiedShort: [String: [String]] = [:]
    private(set) var partialPages: Set<String> = []
    private(set) var pagesNeedingRetry: Set<String> = []
    /// Keep large list publications away from the time-critical muted-standby handoff.
    @ObservationIgnored var playbackHandoffBusy: () -> Bool = { false }
    @ObservationIgnored private var likedSync: Task<Void, Never>?

    /// Loads the library if it has never been loaded for the listener signed in now.
    func loadLibraryIfNeeded() async {
        guard service.isSignedIn else { clearLibrarySnapshots(); return }
        let listener = service.listenerKey
        if libraryFetched, libraryListener == listener, !library.isLoading { return }
        cacheCurrentListener()
        // No `libraryListener != listener` here: after switching away while the other listener's
        // first fetch is still out, `libraryListener` is still this listener but the page on screen
        // is that fetch's spinner. The early return above already covers a loaded page.
        if let listener, let snapshot = librarySnapshots[listener] {
            // Android's `clearListenerState(restoreCached = true)`: the listener's own page is up
            // at once; the fetch below refreshes it behind the reader.
            library = .success(snapshot)
            libraryListener = listener
            libraryFetched = true
            await fetchLibrary()
            return
        }
        await loadLibrary()
    }

    /// Files the outgoing listener's page under their own key as the identity changes
    /// (Android's `cacheCurrentListener()`). The key is `libraryListener` — who the page was
    /// fetched for — so a page in flight for one listener is never filed under another's.
    private func cacheCurrentListener() {
        guard let leaving = libraryListener, leaving != service.listenerKey, let page = library.value else { return }
        librarySnapshots[leaving] = page
    }

    /// Cached artist release items (albums / EPs / singles) keyed by artist browseId or normalized
    /// artist name so album pages can display "More from [Artist]" instantaneously without extra
    /// network traffic or mutating the active navigation `pages` store.
    private(set) var artistReleasesCache: [String: [ShelfItem]] = [:]
    @ObservationIgnored private var artistReleasesInFlight: Set<String> = []

    /// Drops cached library snapshots and detail pages when the app language changes so YouTube
    /// Music data reloads with the newly selected `hl`/`gl` locale.
    func invalidateForLanguageChange() {
        librarySnapshots.removeAll()
        libraryFetched = false
        libraryStale = true
        for id in Array(pageLoads.keys) { cancelPageLoad(id) }
        pageListeners.removeAll()
        pageResumeTokens.removeAll()
        pageExpectedCounts.removeAll()
        terminalShort.removeAll()
        verifiedShort.removeAll()
        partialPages.removeAll()
        pagesNeedingRetry.removeAll()
        pages.removeAll()
        artistReleasesCache.removeAll()
    }

    /// Signing out drops every snapshot: nothing that was on screen survives a
    /// sign-out, and whoever signs in next starts from their own fetch.
    private func clearLibrarySnapshots() {
        librarySnapshots.removeAll()
        libraryListener = nil
        libraryFetched = false
        // A write's pending refresh belongs to the listener who left.
        libraryStale = false
        library = .loading
        historyListener = nil
        cachedHomePlaylists = []
        cachedHomePlaylistsListener = nil
    }

    /// MainViewModel's `loadLibrary`: the spinner, then the feed.
    func loadLibrary() async {
        guard service.isSignedIn else { return }
        library = .loading
        await fetchLibrary()
    }

    /// Pull to refresh: the page stays up while the feed is fetched again.
    func refreshLibrary() async {
        guard service.isSignedIn else { return }
        libraryRefreshing = true
        defer { libraryRefreshing = false }
        await fetchLibrary()
    }

    /// MainViewModel's `onLibraryShown`: the picker's list is refreshed every visit, and a library a
    /// write has made stale is fetched again.
    func libraryShown() async {
        await loadPlaylists()
        guard libraryStale else { return }
        libraryStale = false
        if library.value != nil { await refreshLibrary() }
    }

    private func fetchLibrary() async {
        let listener = service.listenerKey
        let next: LoadState<LibraryPage>
        do {
            var page = try await service.library()
            if let token = page.likedContinuation {
                likedSync?.cancel()
                likedSync = Task { [service] in
                    // Stops rather than seeding one account's likes into the next one's session.
                    guard service.listenerKey == listener else { return }
                    await service.syncLikedMusic(from: token)
                }
            }
            page.likedContinuation = nil
            next = page.isEmpty ? .error(L10n.libraryEmpty) : .success(page)
        } catch is CancellationError {
            return
        } catch {
            next = .error(error.localizedDescription)
        }
        guard listener == service.listenerKey else { return }
        library = next
        libraryListener = listener
        libraryFetched = true
        if case .success(let page) = next {
            persistHomePlaylistsCache(from: page, listener: listener)
        }
    }

    /// The library feed's Playlists shelf, rewritten by `edit` (MainViewModel's
    /// `editPlaylistShelf`). YouTube's playlist feed is eventually consistent — a fetch fired the
    /// moment an edit returns answers with the state from before it — so every edit restates the
    /// shelf by hand, and the re-fetch waits for `libraryStale`.
    private func editPlaylistShelf(_ edit: ([ShelfItem]) -> [ShelfItem]) {
        guard var page = library.value else { return }
        let title = YTMusicRepository.playlistsShelfTitle
        let index = page.shelves.firstIndex { $0.title == title }
        let existing = index.map { page.shelves[$0].items } ?? []
        let items = edit(existing)
        if let index {
            if items == existing { return }
            if items.isEmpty {
                // Emptied by deleting the last playlist: the heading goes, the create tile stays.
                page.shelves.remove(at: index)
            } else {
                page.shelves[index].items = items
            }
        } else {
            guard !items.isEmpty else { return }
            // The account's first playlist: the feed never had a shelf to send, and it leads.
            page.shelves.insert(HomeShelf(title: title, items: items), at: 0)
        }
        library = .success(page)
    }

    // MARK: - The account's playlists

    /// The playlists a track can be added to (the picker), newest first.
    private(set) var playlists: [UserPlaylist] = []
    private(set) var playlistsLoading = false
    /// Which playlists the account made, by browse id; absent means nobody has asked yet.
    private(set) var playlistOwned: [String: Bool] = [:]
    @ObservationIgnored private var ownershipInFlight: Set<String> = []
    /// Whose `playlists` and `playlistOwned` these are.
    @ObservationIgnored private var playlistsListener: String?
    /// The load that is out, joined by anyone who asks meanwhile rather than turned away empty.
    @ObservationIgnored private var playlistsLoad: Task<Void, Never>?
    /// Bumped each time another listener's playlists are dropped. A load that began before the bump
    /// is stale even when the listener has come back (A → B → A): its answer predates the newer load.
    @ObservationIgnored private var playlistsGeneration = 0

    /// Android's `clearListenerState`: the playlists and who made them answer "who is asking", so
    /// another listener's are dropped before this one's are read or written. A load still out for
    /// the listener who left never clears `playlistsLoading`, so that goes too.
    private func dropAnotherListenersPlaylists() {
        let listener = service.listenerKey
        guard listener != playlistsListener else { return }
        playlistsListener = listener
        playlistsGeneration += 1
        playlists = []
        playlistsLoading = false
        playlistsLoad = nil
        playlistOwned = [:]
        ownershipInFlight = []
    }

    /// Re-fetched rather than cached for the session: playlists are edited here.
    /// A call while a load is out waits for that load, so whoever reads `playlists` next sees it.
    func loadPlaylists() async {
        dropAnotherListenersPlaylists()
        guard service.isSignedIn else { return }
        if let playlistsLoad { return await playlistsLoad.value }
        let listener = service.listenerKey
        let generation = playlistsGeneration
        playlistsLoading = true
        let load = Task {
            let loaded = try? await service.userPlaylists()
            // A switch while this was out has already dropped it, and may have started the next
            // listener's load.
            guard listener == service.listenerKey, generation == playlistsGeneration else { return }
            if let loaded { playlists = loaded }
            playlistsLoading = false
            playlistsLoad = nil
            persistHomePlaylistsCache(from: library.value, listener: listener)
        }
        playlistsLoad = load
        await load.value
    }

    /// Loads the playlists unless this listener's are already here.
    func loadPlaylistsIfNeeded() async {
        dropAnotherListenersPlaylists()
        if playlists.isEmpty { await loadPlaylists() }
    }

    /// Whether `browseId` is a playlist this account can edit — only ever yes for one confirmed
    /// as the account's own (MainViewModel's `editablePlaylist`). Saved-from-someone-else
    /// playlists are listed exactly like owned ones, so membership alone would offer Rename and
    /// Delete on a stranger's playlist.
    func editablePlaylist(_ browseId: String?) -> UserPlaylist? {
        guard let browseId, playlistsListener == service.listenerKey, playlistOwned[browseId] == true else { return nil }
        return playlists.first { $0.browseId == browseId }
    }

    /// Finds out who made the playlist at `browseId` if nobody has asked yet — only for playlists
    /// in this library, the only ones that could turn out editable.
    func resolvePlaylistOwnership(_ browseId: String?) async {
        dropAnotherListenersPlaylists()
        guard service.isSignedIn, let browseId else { return }
        guard playlistOwned[browseId] == nil, !ownershipInFlight.contains(browseId) else { return }
        guard playlists.contains(where: { $0.browseId == browseId }) else { return }
        let listener = service.listenerKey
        ownershipInFlight.insert(browseId)
        defer { if listener == service.listenerKey { ownershipInFlight.remove(browseId) } }
        // `try?` flattens: nil is a failed lookup or a page that didn't say, both "ask again later".
        if let owned = try? await service.playlistOwned(browseId), listener == service.listenerKey {
            playlistOwned[browseId] = owned
        }
    }

    /// `listener` is who asked: a verdict that lands after a switch is the last listener's, not this one's.
    func setPlaylistOwned(_ browseId: String, _ owned: Bool, askedBy listener: String?) {
        guard listener == service.listenerKey else { return }
        dropAnotherListenersPlaylists()
        playlistOwned[browseId] = owned
    }

    /// Adds `songs` to `playlist` from the picker. Not optimistic: YouTube has no objection to a
    /// duplicate, so the playlist is checked first (its open page, or a fresh fetch) and a track
    /// already in it is never sent. Returns whether everything was already there, for the notice;
    /// nil when the write failed.
    @discardableResult
    func addToPlaylist(_ playlist: UserPlaylist, songs: [Song]) async -> Bool? {
        guard service.isSignedIn, !songs.isEmpty else { return nil }
        var known = pages[playlist.browseId]?.songs.value
        if known == nil { known = try? await service.allSongs(playlist.browseId) }
        let knownIds = Set((known ?? []).map(\.videoId))
        let fresh = songs.filter { !knownIds.contains($0.videoId) }
        if fresh.isEmpty { return true }
        do {
            let added = try await service.addToPlaylist(playlistId: playlist.playlistId, videoIds: fresh.map(\.videoId))
            libraryStale = true
            for song in fresh { appendToOpenPlaylist(playlist.browseId, song: song, setVideoId: added[song.videoId]) }
            return false
        } catch {
            return nil
        }
    }

    /// Adds `songs` to every playlist in `playlists` — the picker's ticked rows — and reports how
    /// each went, once, when they all have (MainViewModel's `addToPlaylists`).
    ///
    /// One at a time rather than all at once: each check reads the playlist it is about, and a
    /// burst of parallel edits is exactly what YouTube answers with a rate limit. The duplicate
    /// check is per playlist, so a track already in one of them is skipped there and still added
    /// to the rest. Nil when there is nothing to add or nobody signed in, which is also when
    /// Android leaves no notice.
    func addToPlaylists(_ playlists: [UserPlaylist], songs: [Song]) async -> PlaylistAddSummary? {
        guard service.isSignedIn, !songs.isEmpty, !playlists.isEmpty else { return nil }
        var summary = PlaylistAddSummary()
        for playlist in playlists {
            switch await addToPlaylist(playlist, songs: songs) {
            case true?: summary.alreadyThere += 1
            case false?: summary.added += 1
            case nil: summary.failed += 1
            }
        }
        return summary
    }

    /// Creates a playlist, seeded with the tracks that opened the picker in the same request, so it
    /// can't half-succeed into an empty playlist (MainViewModel's `createPlaylist`).
    func createPlaylist(title: String, privacy: PlaylistPrivacy, songs: [Song]) async {
        guard service.isSignedIn else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? L10n.newPlaylist : trimmed
        let listener = service.listenerKey
        guard let playlistId = try? await service.createPlaylist(title: name, privacy: privacy, videoIds: songs.map(\.videoId)),
              listener == service.listenerKey else { return }
        let created = UserPlaylist(
            playlistId: playlistId,
            title: name,
            subtitle: songs.isEmpty ? "" : L10n.songCountPlural(songs.count),
            thumbnailUrl: songs.first?.thumbnailUrl
        )
        // The owner by construction, so its card is editable the moment it appears.
        setPlaylistOwned(created.browseId, true, askedBy: listener)
        libraryStale = true
        playlists = [created] + playlists.filter { $0.playlistId != created.playlistId }
        editPlaylistShelf { items in
            [ShelfItem(title: created.title, subtitle: created.subtitle, thumbnailUrl: created.thumbnailUrl, videoId: nil, browseId: created.browseId)]
                + items.filter { $0.browseId != created.browseId }
        }
    }

    /// Drops `song` from the playlist page it is being read on, taking the row out from under the
    /// reader rather than waiting for a re-fetch.
    func removeFromPlaylist(_ browseId: String, song: Song) async {
        guard let setVideoId = song.setVideoId, service.isSignedIn else { return }
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        do {
            try await service.removeFromPlaylist(playlistId: playlistId, entries: [PlaylistEntryRef(setVideoId: setVideoId, videoId: song.videoId)])
            libraryStale = true
            updatePage(browseId) { page in
                guard let songs = page.songs.value else { return }
                page.songs = .success(songs.filter { $0.setVideoId != setVideoId })
            }
        } catch {}
    }

    /// Replaces `oldSong` in a user-owned playlist with `newSong` (adds the new version first so
    /// the track is never lost if the add fails, then removes the old `setVideoId` entry and updates
    /// the cached page in place).
    @discardableResult
    func replaceTrackInPlaylist(playlist: UserPlaylist, oldSong: Song, newSong: Song) async -> Bool {
        guard service.isSignedIn, oldSong.videoId != newSong.videoId else { return false }
        let browseId = playlist.browseId
        var currentSongs = pages[browseId]?.songs.value
        if currentSongs == nil {
            currentSongs = try? await service.allSongs(browseId)
        }
        guard let list = currentSongs,
              let oldIndex = list.firstIndex(where: {
                  if let svid = oldSong.setVideoId, !svid.isEmpty, let itemSvid = $0.setVideoId {
                      return itemSvid == svid
                  }
                  return $0.videoId == oldSong.videoId
              }) else {
            return false
        }
        let targetOld = list[oldIndex]
        do {
            let added = try await service.addToPlaylist(playlistId: playlist.playlistId, videoIds: [newSong.videoId])
            var updatedSong = newSong
            updatedSong.setVideoId = added[newSong.videoId]
            if let oldSetId = targetOld.setVideoId, !oldSetId.isEmpty {
                try? await service.removeFromPlaylist(
                    playlistId: playlist.playlistId,
                    entries: [PlaylistEntryRef(setVideoId: oldSetId, videoId: targetOld.videoId)]
                )
            }
            libraryStale = true
            updatePage(browseId) { page in
                guard var songs = page.songs.value else { return }
                if let idx = songs.firstIndex(where: {
                    if let oldSetId = targetOld.setVideoId, !oldSetId.isEmpty {
                        return $0.setVideoId == oldSetId
                    }
                    return $0.videoId == targetOld.videoId
                }) {
                    songs[idx] = updatedSong
                    page.songs = .success(songs)
                }
            }
            return true
        } catch {
            return false
        }
    }

    /// Drops several entries from a playlist in one edit (the Edit sheet's multi-select delete).
    /// Rows without a per-entry id can't be named to YouTube and are left alone; the open page
    /// follows the removal. False when the write failed or nothing could be named.
    @discardableResult
    func removeSongsFromPlaylist(_ browseId: String, songs: [Song]) async -> Bool {
        let entries = songs.compactMap { song -> PlaylistEntryRef? in
            guard let setVideoId = song.setVideoId, !setVideoId.isEmpty else { return nil }
            return PlaylistEntryRef(setVideoId: setVideoId, videoId: song.videoId)
        }
        guard !entries.isEmpty, service.isSignedIn else { return false }
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        do {
            try await service.removeFromPlaylist(playlistId: playlistId, entries: entries)
        } catch {
            return false
        }
        libraryStale = true
        let removed = Set(entries.map(\.setVideoId))
        updatePage(browseId) { page in
            guard let songs = page.songs.value else { return }
            page.songs = .success(songs.filter { song in
                guard let setVideoId = song.setVideoId else { return true }
                return !removed.contains(setVideoId)
            })
        }
        return true
    }

    func finishPlaylistLoadForEdit(_ item: BrowseItem) async {
        let id = item.browseId
        if let load = pageLoads[id] {
            await load.task.value
        } else if partialPages.contains(id), verifiedShort[id] != pages[id]?.songs.value?.map({ $0.setVideoId ?? "" }) {
            await ensurePage(id, seed: item, type: .playlist)
        }
    }

    /// A single drag down a long playlist should not move every intervening row.
    /// Always use concrete successor IDs, including at the end of a visible list.
    nonisolated static func reorderMoves(server: [String], final: [String])
        -> [(entry: String, before: String)]? {
        guard !server.isEmpty, server.count == final.count, !server.contains(""),
              Set(server).count == server.count, Set(server) == Set(final) else { return nil }
        guard let first = server.indices.first(where: { server[$0] != final[$0] }) else { return [] }
        if let to = final.firstIndex(of: server[first]), to > first {
            var trial = server
            let moved = trial.remove(at: first)
            trial.insert(moved, at: to)
            if trial == final {
                if to + 1 < final.count { return [(moved, final[to + 1])] }
                let previous = final[to - 1]
                if to == first + 1 { return [(previous, moved)] }
                return [(moved, previous), (previous, moved)]
            }
        }
        var current = server
        var moves: [(entry: String, before: String)] = []
        for index in final.indices where current[index] != final[index] {
            guard let from = current.firstIndex(of: final[index]) else { return nil }
            moves.append((final[index], current[index]))
            let moved = current.remove(at: from)
            current.insert(moved, at: index)
        }
        return moves
    }

    @discardableResult
    func commitPlaylistOrder(_ browseId: String, final: [Song], server: [Song]) async -> Bool {
        let listener = service.listenerKey
        let ids = server.map { $0.setVideoId ?? "" }
        let target = final.map { $0.setVideoId ?? "" }
        guard service.isSignedIn, editablePlaylist(browseId) != nil,
              pageLoads[browseId] == nil, pageResumeTokens[browseId] == nil,
              !partialPages.contains(browseId) || verifiedShort[browseId] == ids,
              pages[browseId]?.songs.value?.map({ $0.setVideoId ?? "" }) == ids,
              let moves = Self.reorderMoves(server: ids, final: target) else { return false }
        if moves.isEmpty { return true }
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        let generation = pageGeneration[browseId]
        libraryStale = true
        do {
            for move in moves {
                guard service.listenerKey == listener, pageGeneration[browseId] == generation,
                      pageLoads[browseId] == nil else { return false }
                try await service.moveInPlaylist(playlistId: playlistId, setVideoId: move.entry,
                                                 successorSetVideoId: move.before)
            }
        } catch {
            // Re-read via the normal paginated path; allSongs can silently stop at a prefix.
            if listener == service.listenerKey, generation == pageGeneration[browseId] {
                await openPage(browseId, seed: nil, type: .playlist)
            }
            return false
        }
        guard service.listenerKey == listener, pageGeneration[browseId] == generation,
              pages[browseId]?.songs.value?.map({ $0.setVideoId ?? "" }) == ids else { return false }
        if verifiedShort[browseId] != nil { verifiedShort[browseId] = target }
        updatePage(browseId) { $0.songs = .success(final) }
        return true
    }

    /// Adds one of a playlist's suggestions to it: out of the Suggested section and into the
    /// track list, per-entry id included so "Remove from this playlist" works on it at once.
    func addSuggestedSong(_ browseId: String, song: Song) async {
        guard service.isSignedIn else { return }
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        guard let added = try? await service.addToPlaylist(playlistId: playlistId, videoIds: [song.videoId]) else { return }
        libraryStale = true
        updatePage(browseId) { page in
            page.suggestedSongs.removeAll { $0.videoId == song.videoId }
        }
        appendToOpenPlaylist(browseId, song: song, setVideoId: added[song.videoId])
    }

    /// Puts `song` at the end of the open playlist page — where YouTube puts it. An empty playlist
    /// counts as open (its "No tracks here" is replaced); a failed or loading page is left alone.
    private func appendToOpenPlaylist(_ browseId: String, song: Song, setVideoId: String?) {
        updatePage(browseId) { page in
            let songs: [Song]
            switch page.songs {
            case .success(let loaded): songs = loaded
            case .error(let message) where message == L10n.noTracksHere: songs = []
            default: return
            }
            guard !songs.contains(where: { $0.videoId == song.videoId }) else { return }
            var row = song
            row.setVideoId = setVideoId
            if row.thumbnailUrl == nil { row.thumbnailUrl = page.thumbnailUrl }
            page.songs = .success(songs + [row])
        }
    }

    /// Renames a playlist and restates the name everywhere it is drawn: the picker, the library
    /// card, and its open page.
    func renamePlaylist(_ playlist: UserPlaylist, to title: String) async {
        guard service.isSignedIn else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != playlist.title else { return }
        guard (try? await service.renamePlaylist(playlistId: playlist.playlistId, title: name)) != nil else { return }
        playlists = playlists.map { entry in
            guard entry.playlistId == playlist.playlistId else { return entry }
            var renamed = entry
            renamed.title = name
            return renamed
        }
        editPlaylistShelf { items in
            items.map { item in
                guard item.browseId == playlist.browseId else { return item }
                var renamed = item
                renamed.title = name
                return renamed
            }
        }
        updatePage(playlist.browseId) { $0.title = name }
        libraryStale = true
    }

    func deletePlaylist(_ playlist: UserPlaylist) async {
        guard service.isSignedIn else { return }
        guard (try? await service.deletePlaylist(playlistId: playlist.playlistId)) != nil else { return }
        playlists.removeAll { $0.playlistId == playlist.playlistId }
        editPlaylistShelf { items in items.filter { $0.browseId != playlist.browseId } }
        // Its page may be the one open; a deleted playlist has nothing left to show.
        cancelPageLoad(playlist.browseId)
        pageListeners[playlist.browseId] = nil
        pageResumeTokens[playlist.browseId] = nil
        pageExpectedCounts[playlist.browseId] = nil
        partialPages.remove(playlist.browseId)
        pagesNeedingRetry.remove(playlist.browseId)
        pages[playlist.browseId] = nil
        closePages(playlist.browseId)
        libraryStale = true
    }

    // MARK: - Pages

    /// The album, artist and playlist pages that are open, by browse id.
    private(set) var pages: [String: DetailPage] = [:]
    @ObservationIgnored private var pageGeneration: [String: Int] = [:]

    func page(_ browseId: String) -> DetailPage? { pages[browseId] }

    private func updatePage(_ browseId: String, _ change: (inout DetailPage) -> Void) {
        guard var page = pages[browseId] else { return }
        change(&page)
        pages[browseId] = page
    }

    /// True for both Swift structured-concurrency cancellations and URLSession cancelled requests,
    /// which occur transiently during orientation changes and must never overwrite loaded content.
    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// Guard against corrupted YouTube Music `artistId` links (e.g. a Nan Quan Mama track whose
    /// `artistId` resolves to an unrelated channel like "Cheikh Krimo"). When the returned channel
    /// name disagrees with the displayed artist name, searches YouTube Music by the displayed name:
    /// - If the current `browseId` appears in the search results (valid cross-script alias such as
    ///   "周杰倫" ↔ "Jay Chou"), keeps the loaded page.
    /// - Otherwise loads the top matching official / Topic artist channel for the displayed name.
    private func resolveMismatchedArtistIfNeeded(browseId: String, expectedName: String, loaded: ArtistPage) async -> ArtistPage {
        let primaryExpected = Self.primaryArtistName(expectedName)
        guard !primaryExpected.isEmpty else { return loaded }
        let loadedName = loaded.name ?? ""
        if !loadedName.isEmpty && Self.artistNamesMatchDirectly(expected: expectedName, actual: loadedName) {
            return loaded
        }
        guard let candidates = try? await service.searchArtists(primaryExpected), !candidates.isEmpty else {
            return loaded
        }
        // Valid bilingual/cross-script alias (e.g. "周杰倫" returning "Jay Chou" with same channelId).
        if candidates.contains(where: { $0.browseId == browseId }) {
            return loaded
        }
        var best: BrowseItem?
        for candidate in candidates where candidate.browseId != browseId {
            if Self.artistNamesMatchDirectly(expected: expectedName, actual: candidate.title) {
                best = candidate
                break
            }
        }
        if best == nil {
            best = candidates.first { $0.browseId != browseId }
        }
        guard let matched = best, let corrected = try? await service.artistPage(matched.browseId) else {
            return loaded
        }
        return corrected
    }

    private static let ignoredArtistTokens: Set<String> = ["topic", "official", "music", "vevo", "the"]

    private static func primaryArtistName(_ raw: String) -> String {
        var value: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes: [String] = [" - Topic", " - topic", " – Topic", " — Topic"]
        for suffix in suffixes where value.hasSuffix(suffix) {
            value = String(value.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let separators: [String] = [" feat. ", " ft. ", " Feat. ", " Ft. ", " & ", ", ", "、", " / ", " x ", " X "]
        for sep in separators {
            if let range = value.range(of: sep) {
                let head: String = value[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty {
                    value = head
                    break
                }
            }
        }
        return value
    }

    private static func normalizeArtistForMatch(_ raw: String) -> String {
        var value: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes: [String] = [" - Topic", " - topic", " – Topic", " — Topic", " VEVO", "VEVO", " Official"]
        for suffix in suffixes where value.hasSuffix(suffix) {
            value = String(value.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let folded: String = value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        var kept = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                kept.append(scalar)
            }
        }
        return String(kept)
    }

    private static func artistMatchTokens(_ raw: String) -> Set<String> {
        let folded: String = raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        var tokens: Set<String> = []
        var current = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(scalar)
            } else if !current.isEmpty {
                let word: String = String(current)
                if word.count >= 2 && !ignoredArtistTokens.contains(word) {
                    tokens.insert(word)
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            let word: String = String(current)
            if word.count >= 2 && !ignoredArtistTokens.contains(word) {
                tokens.insert(word)
            }
        }
        return tokens
    }

    private static func artistNamesMatchDirectly(expected: String, actual: String) -> Bool {
        let expFull: String = normalizeArtistForMatch(expected)
        let expPrimary: String = normalizeArtistForMatch(primaryArtistName(expected))
        let actFull: String = normalizeArtistForMatch(actual)
        guard !expFull.isEmpty, !actFull.isEmpty else { return false }
        if expFull == actFull || expPrimary == actFull { return true }
        if actFull.count >= 2 && (expFull.contains(actFull) || actFull.contains(expFull)) { return true }
        if expPrimary.count >= 2 && actFull.count >= 2 {
            if expPrimary.contains(actFull) || actFull.contains(expPrimary) { return true }
        }
        let expTokens: Set<String> = artistMatchTokens(expected)
        let actTokens: Set<String> = artistMatchTokens(actual)
        if !expTokens.isEmpty && !actTokens.isEmpty && !expTokens.isDisjoint(with: actTokens) {
            return true
        }
        return false
    }

    /// Explicit refresh, or the first time a page is opened. Both share the store's active job.
    func openPage(_ browseId: String, seed: BrowseItem?, type: BrowseType) async {
        await loadPage(browseId, seed: seed, type: type, force: true)
    }

    /// Re-entry and rotation keep completed pages, but resume any unfinished continuation.
    func ensurePage(_ browseId: String, seed: BrowseItem?, type: BrowseType) async {
        await loadPage(browseId, seed: seed, type: type, force: false)
    }

    private func cancelPageLoad(_ browseId: String) {
        terminalShort.remove(browseId)
        verifiedShort[browseId] = nil
        pageLoads.removeValue(forKey: browseId)?.task.cancel()
        pageGeneration[browseId, default: 0] += 1
    }

    private func loadPage(_ browseId: String, seed: BrowseItem?, type fallback: BrowseType, force: Bool) async {
        let listener = service.listenerKey
        let context = listener ?? ""
        if let running = pageLoads[browseId], running.listener == listener {
            await running.task.value
            return
        }
        if let old = pageListeners[browseId], old != context {
            cancelPageLoad(browseId)
            pageResumeTokens[browseId] = nil
            pageExpectedCounts[browseId] = nil
            partialPages.remove(browseId)
            pagesNeedingRetry.remove(browseId)
            pages[browseId] = nil
        }
        pageListeners[browseId] = context
        let type = BrowseType.of(browseId: browseId, fallback: seed?.type ?? fallback)
        if !force, pages[browseId]?.songs.value != nil, !partialPages.contains(browseId) { return }
        if force, !partialPages.contains(browseId) { pageExpectedCounts[browseId] = nil }
        if type == .playlist, !LocalBrowseID.isLocal(browseId),
           let hint = Self.playlistCount(in: seed?.subtitle), pageExpectedCounts[browseId] == nil {
            pageExpectedCounts[browseId] = hint
        }

        verifiedShort[browseId] = nil
        terminalShort.remove(browseId)
        let id = UUID()
        let task = Task<Void, Never>(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.pageLoads[browseId]?.id == id { self.pageLoads[browseId] = nil }
            }
            guard !Task.isCancelled, self.service.listenerKey == listener else { return }
            self.pagesNeedingRetry.remove(browseId)
            if !force, let token = self.pageResumeTokens[browseId],
               let generation = self.pageGeneration[browseId], self.pages[browseId]?.songs.value != nil {
                await self.fillIn(browseId, token: token, generation: generation, listener: listener)
            } else {
                await self.fetchPage(browseId, seed: seed, type: type, listener: listener)
            }
            // A stale token or a prematurely terminal page can be repaired once with a fresh chain.
            // Do not loop indefinitely when the catalogue counts unavailable/deleted songs.
            if type == .playlist, self.pagesNeedingRetry.contains(browseId),
               !Task.isCancelled, self.service.listenerKey == listener {
                guard (try? await Task.sleep(for: .milliseconds(650))) != nil else { return }
                let firstIDs: [String]? = self.terminalShort.remove(browseId) != nil
                    ? self.pages[browseId]?.songs.value?.map({ $0.setVideoId ?? "" }) : nil
                self.pagesNeedingRetry.remove(browseId)
                await self.fetchPage(browseId, seed: seed, type: type, listener: listener)
                // Never bless a pair of truncated page prefixes as a nearly complete list.
                if let firstIDs, self.terminalShort.contains(browseId),
                   let expected = self.pageExpectedCounts[browseId],
                   expected - firstIDs.count <= max(1, expected / 100),
                   self.pageLoads[browseId]?.id == id, self.service.listenerKey == listener,
                   self.pages[browseId]?.songs.value?.map({ $0.setVideoId ?? "" }) == firstIDs {
                    self.verifiedShort[browseId] = firstIDs
                }
            }
        }
        pageLoads[browseId] = PageLoad(id: id, listener: listener, task: task)
        await task.value
    }

    /// An exact count is only a hint for detecting a prematurely terminal response. Do not treat
    /// abbreviated/approximate counts as authoritative, or discard real rows if the count is stale.
    private static func playlistCount(in subtitle: String?) -> Int? {
        guard let subtitle else { return nil }
        for part in subtitle.components(separatedBy: CharacterSet(charactersIn: "•·")) {
            guard let token = ShelfLocalization.trackCountToken(part),
                  !token.contains("+"), !token.contains("."),
                  let count = Int(token.replacingOccurrences(of: ",", with: "")), count >= 0 else { continue }
            return count
        }
        return nil
    }

    private func pageIsCurrent(_ browseId: String, generation: Int, listener: String?) -> Bool {
        !Task.isCancelled && pageGeneration[browseId] == generation && service.listenerKey == listener
    }

    /// Opens the seed immediately, then follows its continuation chain behind the reader.
    private func fetchPage(_ browseId: String, seed: BrowseItem?, type: BrowseType, listener: String?) async {
        let previous = pages[browseId]
        let generation = (pageGeneration[browseId] ?? 0) + 1
        pageGeneration[browseId] = generation
        let title = seed?.title ?? previous?.title ?? ""
        let subtitle = seed?.subtitle ?? previous?.subtitle ?? ""
        let thumbnail = seed?.thumbnailUrl ?? previous?.thumbnailUrl
        // Only reset to `.loading` if there are no songs loaded yet; prevents rotation rebuilds
        // from flashing an empty state or wiping loaded tracks.
        if previous?.songs.value == nil {
            pages[browseId] = DetailPage(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnail, songs: .loading, type: type)
        }

        var loaded = DetailPage(browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnail, songs: .loading, type: type)
        var more: String?
        var rebuilding: [Song]?
        var terminalCount: Int?
        if let downloaded = service.downloadedPlaylistSongs(browseId) {
            pageExpectedCounts[browseId] = nil
            loaded.songs = downloaded.isEmpty ? .error(L10n.downloadedPlaylistEmpty) : .success(downloaded)
        } else if type == .artist {
            do {
                var artist = try await service.artistPage(browseId)
                // Artist Resolution Guard: YouTube Music occasionally binds an unrelated channel id
                // to a track (e.g. "Nan Quan Mama" -> "Cheikh Krimo"). Verify the returned channel
                // against the song's displayed artist name and re-resolve via artist search if mismatched.
                if !title.isEmpty {
                    artist = await resolveMismatchedArtistIfNeeded(browseId: browseId, expectedName: title, loaded: artist)
                }
                loaded.sections = artist.sections
                if let art = artist.thumbnailUrl { loaded.thumbnailUrl = art }
                if let name = artist.name, !name.isEmpty { loaded.title = name }
                loaded.description = artist.description
                loaded.subscriberCountText = artist.subscriberCountText
                loaded.monthlyListenerCount = artist.monthlyListenerCount
                loaded.subscription = artist.subscription
                loaded.songs = artist.songs.isEmpty ? .error(L10n.noTracksHere) : .success(artist.songs.withArtwork(thumbnail ?? artist.thumbnailUrl))
            } catch {
                guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
                if Self.isCancellation(error) {
                    if let previous { pages[browseId] = previous }
                    if type == .playlist { partialPages.insert(browseId); pagesNeedingRetry.insert(browseId) }
                    return
                }
                if type == .playlist, let previous, previous.songs.value != nil {
                    partialPages.insert(browseId)
                    pagesNeedingRetry.insert(browseId)
                    return
                }
                loaded.songs = .error(error.localizedDescription)
            }
        } else {
            do {
                let first = try await service.browseSongs(browseId)
                guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
                if let owned = first.owned { setPlaylistOwned(browseId, owned, askedBy: listener) }
                if let header = first.header {
                    if title.isEmpty { loaded.title = header.title }
                    // Album cards often carry only the artist; the header adds the year.
                    if type == .album, !header.subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    } else if subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    }
                    if thumbnail == nil { loaded.thumbnailUrl = header.thumbnailUrl }
                }
                loaded.description = first.description
                if type == .playlist, let count = Self.playlistCount(in: first.header?.subtitle) {
                    pageExpectedCounts[browseId] = count
                }
                if first.songs.isEmpty, first.continuation == nil {
                    if type == .playlist, let previous, let songs = previous.songs.value, !songs.isEmpty,
                       pageExpectedCounts[browseId] != 0,
                       partialPages.contains(browseId) || (pageExpectedCounts[browseId] ?? 0) > 0 {
                        partialPages.insert(browseId)
                        pagesNeedingRetry.insert(browseId)
                        return
                    }
                    loaded.songs = .error(L10n.noTracksHere)
                } else {
                    more = first.continuation
                    loaded.suggestedSongs = first.suggested.withArtwork(loaded.thumbnailUrl)
                    loaded.library = first.library
                    let firstRows = first.songs.withArtwork(loaded.thumbnailUrl)
                    if more == nil { terminalCount = firstRows.count }
                    // On a recovery where the fresh prefix agrees, keep the rows already loaded
                    // instead of flashing back from 200 to 100. A changed prefix is a real edit.
                    if type == .playlist, let oldRows = previous?.songs.value,
                       oldRows.count > firstRows.count, !firstRows.isEmpty,
                       zip(oldRows, firstRows).allSatisfy({ Self.pageRowKey($0.0) == Self.pageRowKey($0.1) }),
                       more != nil {
                        loaded.songs = .success(oldRows)
                        // Follow the fresh chain independently. Retaining old visible rows must
                        // not deduplicate away a changed server order or removed entries.
                        rebuilding = firstRows
                    } else if type == .playlist, more == nil,
                              let oldRows = previous?.songs.value, oldRows.count > firstRows.count,
                              (pageExpectedCounts[browseId] ?? 0) > firstRows.count,
                              zip(oldRows, firstRows).allSatisfy({ Self.pageRowKey($0.0) == Self.pageRowKey($0.1) }) {
                        loaded.songs = .success(oldRows)
                    } else {
                        loaded.songs = .success(firstRows)
                    }
                }
            } catch {
                guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
                if Self.isCancellation(error) {
                    if let previous { pages[browseId] = previous }
                    if type == .playlist { partialPages.insert(browseId); pagesNeedingRetry.insert(browseId) }
                    return
                }
                if type == .playlist, let previous, previous.songs.value != nil {
                    partialPages.insert(browseId)
                    pagesNeedingRetry.insert(browseId)
                    return
                }
                loaded.songs = .error(error.localizedDescription)
            }
        }
        guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
        pages[browseId] = loaded
        pageResumeTokens[browseId] = more
        if let more {
            partialPages.insert(browseId)
            await fillIn(browseId, token: more, generation: generation, listener: listener, rebuilding: rebuilding)
        } else if type == .playlist, let expected = pageExpectedCounts[browseId],
                  (terminalCount ?? loaded.songs.value?.count ?? 0) < expected {
            if let terminalCount, terminalCount > 0, terminalCount == loaded.songs.value?.count {
                terminalShort.insert(browseId)
            }
            partialPages.insert(browseId)
            pagesNeedingRetry.insert(browseId)
        } else if loaded.songs.value != nil || loaded.songs.errorMessage == L10n.noTracksHere {
            partialPages.remove(browseId)
            pagesNeedingRetry.remove(browseId)
        }
    }

    // MARK: - Artist other albums (for Album detail page)

    private static func artistReleasesKey(artistId: String?, artistName: String) -> String? {
        if let artistId = artistId?.trimmingCharacters(in: .whitespacesAndNewlines), !artistId.isEmpty {
            return "id:\(artistId)"
        }
        let normalized = normalizeArtistForMatch(primaryArtistName(artistName))
        return normalized.isEmpty ? nil : "name:\(normalized)"
    }

    /// Returns cached other albums/EPs for an album's main artist, excluding the currently viewed
    /// album (both by `browseId` and by normalized title in case of regional duplicate IDs).
    func cachedOtherAlbums(
        artistId: String?,
        artistName: String,
        excludingAlbumId: String,
        excludingTitle: String
    ) -> [ShelfItem] {
        guard let key = Self.artistReleasesKey(artistId: artistId, artistName: artistName),
              let cached = artistReleasesCache[key],
              !cached.isEmpty else {
            return []
        }
        let normalizedCurrentTitle = Self.normalizeTitleForDedupe(excludingTitle)
        return cached.filter { item in
            guard let id = item.browseId, !id.isEmpty else { return false }
            if id == excludingAlbumId { return false }
            if !normalizedCurrentTitle.isEmpty,
               Self.normalizeTitleForDedupe(item.title) == normalizedCurrentTitle {
                return false
            }
            return true
        }
    }

    /// Fetches and caches the main artist's albums/EPs asynchronously in the background.
    /// Reuses an already-loaded `ArtistPage` from `pages` when available to avoid redundant requests.
    func loadArtistOtherAlbumsIfNeeded(artistId: String?, artistName: String) async {
        let trimmedName = Self.primaryArtistName(artistName)
        guard let key = Self.artistReleasesKey(artistId: artistId, artistName: trimmedName) else { return }
        if artistReleasesCache[key] != nil { return }
        guard artistReleasesInFlight.insert(key).inserted else { return }
        defer { artistReleasesInFlight.remove(key) }

        // Fast path: reuse sections if this artist's page is already in memory.
        if let artistId, !artistId.isEmpty, let existingArtist = pages[artistId], existingArtist.type == .artist,
           !existingArtist.sections.isEmpty {
            artistReleasesCache[key] = Self.extractAlbumReleases(from: existingArtist.sections)
            return
        }

        do {
            var resolvedArtist: ArtistPage?
            if let artistId = artistId?.trimmingCharacters(in: .whitespacesAndNewlines), !artistId.isEmpty {
                var loaded = try await service.artistPage(artistId)
                if !trimmedName.isEmpty {
                    loaded = await resolveMismatchedArtistIfNeeded(browseId: artistId, expectedName: trimmedName, loaded: loaded)
                }
                resolvedArtist = loaded
            } else if !trimmedName.isEmpty {
                let candidates = try await service.searchArtists(trimmedName)
                if let matched = candidates.first(where: { Self.artistNamesMatchDirectly(expected: trimmedName, actual: $0.title) }) ?? candidates.first {
                    resolvedArtist = try await service.artistPage(matched.browseId)
                }
            }
            guard !Task.isCancelled else { return }
            let releases = resolvedArtist.map { Self.extractAlbumReleases(from: $0.sections) } ?? []
            artistReleasesCache[key] = releases
        } catch {
            if Self.isCancellation(error) || Task.isCancelled { return }
            // Keep uncached on transient failure so reopening later can retry cleanly.
        }
    }

    private static func extractAlbumReleases(from sections: [HomeShelf]) -> [ShelfItem] {
        let albumShelfKeywords = ["album", "single", "ep", "release", "專輯", "专辑", "單曲", "单曲", "唱片", "精選", "精选"]
        let excludedShelfKeywords = ["playlist", "video", "fan", "featured", "related", "播放清單", "播放列表", "影片", "视频", "粉絲", "粉丝", "相關", "相关", "精選演出"]

        var prioritized: [ShelfItem] = []
        var fallback: [ShelfItem] = []

        for shelf in sections {
            let lowerTitle = shelf.title.lowercased()
            if excludedShelfKeywords.contains(where: { lowerTitle.contains($0) }) {
                continue
            }
            let isAlbumShelf = albumShelfKeywords.contains(where: { lowerTitle.contains($0) })
            for item in shelf.items {
                guard let id = item.browseId, !id.isEmpty else { continue }
                let kind = BrowseType.of(browseId: id, fallback: .album)
                guard kind == .album else { continue }
                // Exclude artist channels (`UC...`) or playlists (`VL...`/`PL...`) even if misclassified.
                if id.hasPrefix("UC") || id.hasPrefix("VL") || id.hasPrefix("PL") { continue }
                if isAlbumShelf {
                    prioritized.append(item)
                } else {
                    fallback.append(item)
                }
            }
        }

        let combined = prioritized.isEmpty ? fallback : (prioritized + fallback)
        var seenIds = Set<String>()
        var seenTitles = Set<String>()
        var result: [ShelfItem] = []
        result.reserveCapacity(min(combined.count, 16))
        for item in combined {
            guard let id = item.browseId, seenIds.insert(id).inserted else { continue }
            let normTitle = normalizeTitleForDedupe(item.title)
            if !normTitle.isEmpty, !seenTitles.insert(normTitle).inserted { continue }
            result.append(item)
            if result.count >= 16 { break }
        }
        return result
    }

    private static func normalizeTitleForDedupe(_ raw: String) -> String {
        let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        var scalars = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    /// Playlist-entry identity distinguishes two intentionally repeated songs. For rows with no
    /// entry id, the video id still suppresses overlapping/repeated server pages.
    nonisolated private static func pageRowKey(_ song: Song) -> String {
        if let id = song.setVideoId, !id.isEmpty { return "set:" + id }
        return "video:" + song.videoId
    }

    private func fetchContinuation(_ token: String, browseId: String, generation: Int, listener: String?) async -> YTMusicRepository.SongPage? {
        for attempt in 0..<3 {
            guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return nil }
            if attempt > 0 {
                guard (try? await Task.sleep(for: .milliseconds(attempt == 1 ? 350 : 800))) != nil else { return nil }
            }
            do {
                let page = try await service.moreSongs(token)
                guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return nil }
                return page
            } catch {
                guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return nil }
            }
        }
        return nil
    }

    /// Follows new tokens even when a page adds no rows (e.g. a repeated boundary page). A cycle
    /// or repeated failure is recoverable, never a silent successful end to a partial list.
    private func fillIn(_ browseId: String, token: String, generation: Int, listener: String?, rebuilding: [Song]? = nil) async {
        partialPages.insert(browseId)
        var rebuilt = rebuilding
        // If a fresh chain has not reached the old visible prefix, a lost token must restart
        // that chain rather than append new pages to an unrelated old suffix.
        defer {
            if rebuilt != nil, pagesNeedingRetry.contains(browseId),
               pageIsCurrent(browseId, generation: generation, listener: listener) {
                pageResumeTokens[browseId] = nil
            }
        }
        var next: String? = token
        var seen = Set<String>()
        var emptyPages = 0
        while let current = next {
            guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
            pageResumeTokens[browseId] = current
            guard seen.insert(current).inserted, seen.count <= 100, emptyPages < 12 else {
                pageResumeTokens[browseId] = nil
                pagesNeedingRetry.insert(browseId)
                return
            }
            guard (try? await Task.sleep(for: .milliseconds(160))) != nil else { return }
            guard let fetched = await fetchContinuation(current, browseId: browseId, generation: generation, listener: listener) else {
                if pageIsCurrent(browseId, generation: generation, listener: listener) { pagesNeedingRetry.insert(browseId) }
                return
            }
            guard let page = pages[browseId], let visible = page.songs.value else { return }
            let existing = rebuilt ?? visible
            let fallbackArtwork = page.thumbnailUrl
            let existingSuggested = page.suggestedSongs
            let prepared = await Task.detached(priority: .utility) {
                var known = Set(existing.map(Self.pageRowKey))
                let added = fetched.songs.filter { known.insert(Self.pageRowKey($0)).inserted }.withArtwork(fallbackArtwork)
                var songVideos = Set(existing.map(\.videoId))
                songVideos.formUnion(added.map(\.videoId))
                var knownSuggested = Set(existingSuggested.map(\.videoId))
                let suggested = fetched.suggested.filter {
                    !songVideos.contains($0.videoId) && knownSuggested.insert($0.videoId).inserted
                }.withArtwork(fallbackArtwork)
                return (added: added, suggested: suggested)
            }.value
            guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }

            if !prepared.added.isEmpty || !prepared.suggested.isEmpty {
                // The next page can wait a few frames; clock-aligned audio handoff cannot.
                let holdUntil = ContinuousClock.now + .seconds(11)
                while playbackHandoffBusy(), ContinuousClock.now < holdUntil {
                    guard (try? await Task.sleep(for: .milliseconds(120))) != nil,
                          pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
                }
                guard pageIsCurrent(browseId, generation: generation, listener: listener) else { return }
                if rebuilt != nil { rebuilt = existing + prepared.added }
                updatePage(browseId) { page in
                    let latest = page.songs.value ?? visible
                    if let rebuilt {
                        if rebuilt.count >= latest.count { page.songs = .success(rebuilt) }
                    } else {
                        var known = Set(latest.map(Self.pageRowKey))
                        let added = prepared.added.filter { known.insert(Self.pageRowKey($0)).inserted }
                        if !added.isEmpty { page.songs = .success(latest + added) }
                    }
                    var suggestedIDs = Set(page.suggestedSongs.map(\.videoId))
                    let videos = Set((page.songs.value ?? latest).map(\.videoId))
                    page.suggestedSongs += prepared.suggested.filter {
                        !videos.contains($0.videoId) && suggestedIDs.insert($0.videoId).inserted
                    }
                }
                emptyPages = 0
            } else {
                emptyPages += 1
            }

            next = fetched.continuation
            pageResumeTokens[browseId] = next
        }
        let count = rebuilt?.count ?? pages[browseId]?.songs.value?.count ?? 0
        if let expected = pageExpectedCounts[browseId], count < expected {
            // Never certify a retained suffix from an older, longer snapshot.
            if count > 0, count == pages[browseId]?.songs.value?.count {
                terminalShort.insert(browseId)
            }
            pagesNeedingRetry.insert(browseId)
        } else {
            if let rebuilt {
                updatePage(browseId) { $0.songs = .success(rebuilt) }
            }
            partialPages.remove(browseId)
            pagesNeedingRetry.remove(browseId)
        }
    }

    /// Saves the release to the library or takes it out — optimistic, rolled back if YouTube
    /// refuses; a page YouTube never offered to save has no control and this is a no-op.
    func toggleLibrary(_ browseId: String) async {
        guard service.isSignedIn, let current = pages[browseId]?.library else { return }
        let target = !current.saved
        updatePage(browseId) { $0.library?.saved = target }
        do {
            try await service.setSaved(playlistId: current.playlistId, saved: target)
            libraryStale = true
        } catch {
            updatePage(browseId) { $0.library?.saved = current.saved }
        }
    }

    /// Subscribes to the artist or unsubscribes, the same way. Surviving a refresh is YouTube's:
    /// the page read afterwards states the new answer.
    func toggleSubscription(_ browseId: String) async {
        guard service.isSignedIn, let current = pages[browseId]?.subscription else { return }
        let target = !current.subscribed
        updatePage(browseId) { $0.subscription?.subscribed = target }
        do {
            try await service.setSubscribed(channelId: current.channelId, subscribed: target)
            libraryStale = true
        } catch {
            updatePage(browseId) { $0.subscription?.subscribed = current.subscribed }
        }
    }

    // MARK: - Likes

    /// The open track menu's account state; nil while it is fetched.
    private(set) var songMenu: SongMenu?

    /// Loads the account state behind an opening track menu. A stated LIKE or DISLIKE is taken; the
    /// watch queue's silence is not read as "not liked" (MainViewModel's `loadSongMenu`).
    func loadSongMenu(_ videoId: String) async {
        songMenu = nil
        guard service.isSignedIn, let menu = try? await service.songMenu(videoId: videoId) else { return }
        songMenu = menu
        likeState.rememberStated(menu.likeStatus, for: videoId)
    }

    /// What a rating change does beyond the rating (MainViewModel's `setLike`): Liked Music is out of
    /// date; a song no longer liked leaves the lists that exist because it was; and clearing the
    /// heart also takes the song out of the library, since liking and saving are two flags on
    /// YouTube's side and clearing one would leave it saved with no way left to reach it.
    func ratingChanged(_ videoId: String, from previous: LikeStatus, to status: LikeStatus) async {
        guard service.isSignedIn, previous != status else { return }
        libraryStale = true
        if status != .like { dropFromLikedLists(videoId) }
        if previous == .like && status == .indifferent { await forgetFromLibrary(videoId) }
    }

    private func dropFromLikedLists(_ videoId: String) {
        if var page = library.value, page.likedSongs.contains(where: { $0.videoId == videoId }) {
            page.likedSongs.removeAll { $0.videoId == videoId }
            library = .success(page)
        }
        updatePage(YTMusicRepository.likedMusicBrowseId) { page in
            guard let songs = page.songs.value else { return }
            page.songs = .success(songs.filter { $0.videoId != videoId })
        }
    }

    @discardableResult
    private func forgetFromLibrary(_ videoId: String) async -> Bool {
        guard let menu = try? await service.songMenu(videoId: videoId), menu.inLibrary,
              let token = menu.removeFromLibraryToken else { return false }
        guard (try? await service.setLibraryStatus(token: token)) != nil else { return false }
        if songMenu != nil { songMenu?.inLibrary = false }
        return true
    }

    // MARK: - Replay

    /// Replay's headline cards at the top of the Library; empty until there is listening to show.
    private(set) var replayCards: [ReplayHeroCard] = []
    private(set) var replayMemberSince: String?

    func loadReplay() async {
        let loaded = await service.replayCards()
        replayCards = loaded.cards
        replayMemberSince = loaded.memberSince
    }

    // MARK: - History & persistent caches

    private(set) var history: LoadState<[Song]> = .loading
    @ObservationIgnored private var historyListener: String?
    @ObservationIgnored private var historyLastFetched: ContinuousClock.Instant?
    /// Persisted library playlist shelf items for instant Home "Your Library" rendering on launch.
    private(set) var cachedHomePlaylists: [ShelfItem] = []
    @ObservationIgnored private var cachedHomePlaylistsListener: String?

    private static let recentHistoryCachePrefix = "library_recently_played_cache_v1."
    private static let homePlaylistsCachePrefix = "home_library_playlists_cache_v1."

    private static func cacheKey(prefix: String, listener: String?) -> String {
        prefix + (listener ?? "default")
    }

    /// Synchronously restores cached Recently Played tracks for the active listener so Library can
    /// render the section on frame 0 without jumping when the network refresh lands.
    func restoreCachedHistoryIfNeeded() {
        guard service.isSignedIn else { return }
        let listener = service.listenerKey
        if historyListener == listener, case .success(let existing) = history, !existing.isEmpty { return }
        let key = Self.cacheKey(prefix: Self.recentHistoryCachePrefix, listener: listener)
        guard let data = UserDefaults.standard.data(forKey: key),
              let songs = try? JSONDecoder().decode([Song].self, from: data),
              !songs.isEmpty else { return }
        history = .success(songs)
        historyListener = listener
    }

    private func persistRecentHistoryCache(_ songs: [Song], listener: String?) {
        let key = Self.cacheKey(prefix: Self.recentHistoryCachePrefix, listener: listener)
        let capped = Array(songs.prefix(20))
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(capped) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func restoreCachedHomePlaylistsIfNeeded() {
        guard service.isSignedIn else {
            cachedHomePlaylists = []
            cachedHomePlaylistsListener = nil
            return
        }
        let listener = service.listenerKey
        if cachedHomePlaylistsListener == listener, !cachedHomePlaylists.isEmpty { return }
        let key = Self.cacheKey(prefix: Self.homePlaylistsCachePrefix, listener: listener)
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([ShelfItem].self, from: data),
              !items.isEmpty else {
            cachedHomePlaylists = []
            cachedHomePlaylistsListener = listener
            return
        }
        cachedHomePlaylists = items
        cachedHomePlaylistsListener = listener
    }

    private func persistHomePlaylistsCache(from page: LibraryPage?, listener: String?) {
        guard service.isSignedIn, listener == service.listenerKey else { return }
        let items = collectLibraryPlaylistItems(from: page)
        guard !items.isEmpty else { return }
        cachedHomePlaylists = items
        cachedHomePlaylistsListener = listener
        let key = Self.cacheKey(prefix: Self.homePlaylistsCachePrefix, listener: listener)
        if let data = try? JSONEncoder().encode(Array(items.prefix(20))) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func collectLibraryPlaylistItems(from page: LibraryPage?) -> [ShelfItem] {
        var seen = Set<String>()
        var result: [ShelfItem] = []
        if let page {
            let playlistsTitle = YTMusicRepository.playlistsShelfTitle
            if let shelf = page.shelves.first(where: { $0.title == playlistsTitle }) {
                for item in shelf.items {
                    guard let id = item.browseId, seen.insert(id).inserted else { continue }
                    result.append(item)
                }
            }
        }
        for playlist in playlists where seen.insert(playlist.browseId).inserted {
            result.append(ShelfItem(
                title: playlist.title,
                subtitle: playlist.subtitle,
                thumbnailUrl: playlist.thumbnailUrl,
                videoId: nil,
                browseId: playlist.browseId
            ))
        }
        return result
    }

    /// Playlist cards for the Home screen's horizontal "Your Library / Playlists" shelf:
    /// Pinned Playlists first (in pin order), followed by recent/account playlists without duplicates.
    func homePlaylistItems(pinnedIds: [String], limit: Int = 15) -> [ShelfItem] {
        guard service.isSignedIn else { return [] }
        let live = collectLibraryPlaylistItems(from: library.value)
        let pool = live.isEmpty ? (cachedHomePlaylistsListener == service.listenerKey ? cachedHomePlaylists : []) : live
        guard !pool.isEmpty else { return [] }

        var byId: [String: ShelfItem] = [:]
        for item in pool {
            if let id = item.browseId, byId[id] == nil { byId[id] = item }
        }
        var ordered: [ShelfItem] = []
        var used = Set<String>()
        for id in pinnedIds {
            if let item = byId[id], used.insert(id).inserted {
                ordered.append(item)
            }
        }
        for item in pool {
            guard let id = item.browseId, used.insert(id).inserted else { continue }
            ordered.append(item)
        }
        return Array(ordered.prefix(limit))
    }

    /// Refreshes listening history while keeping any cached Recently Played tracks visible on screen
    /// so the Library screen never collapses and jumps while fetching in the background.
    /// Skips redundant network reloads within 30 s unless `force` is true (e.g. pull-to-refresh).
    func loadHistory(force: Bool = false) async {
        guard service.isSignedIn else {
            history = .error(L10n.historySignInRequired)
            historyListener = nil
            historyLastFetched = nil
            return
        }
        let listener = service.listenerKey
        restoreCachedHistoryIfNeeded()
        let hasCached = historyListener == listener && !(history.value?.isEmpty ?? true)
        if !force, hasCached,
           let last = historyLastFetched,
           ContinuousClock.now - last < .seconds(30) {
            return
        }
        if !hasCached {
            history = .loading
        }
        let next: LoadState<[Song]>
        do {
            let songs = try await service.history()
            if !songs.isEmpty {
                persistRecentHistoryCache(songs, listener: listener)
                next = .success(songs)
            } else {
                next = .error(L10n.historyEmpty)
            }
        } catch is CancellationError {
            return
        } catch {
            if hasCached { return }
            next = .error(error.localizedDescription)
        }
        if listener == service.listenerKey {
            historyLastFetched = .now
            historyListener = listener
            // Avoid replacing an identical song list so active HistoryScreen scrolling never hitches.
            if case .success(let oldSongs) = history,
               case .success(let newSongs) = next,
               oldSongs.count == newSongs.count,
               zip(oldSongs, newSongs).allSatisfy({ $0.videoId == $1.videoId && $0.title == $1.title }) {
                return
            }
            history = next
        }
    }

    // MARK: - Whole releases

    /// The tracks a release page hands its own overflow menu: the sheet opened from the page it
    /// would navigate to has the rows already, and leaves off Play, Shuffle and Open — the buttons
    /// beside the one that opened it (BrowseTarget's `fromCard = false`). Set just before the page
    /// presents the sheet; a card's long-press never sets it.
    @ObservationIgnored var pageMenuContext: (browseId: String, songs: [Song])?

    /// Hands `action` the release's whole track list (MainActivity's `withBrowseSongs`): the rows
    /// already in hand, or the full listing fetched for a card whose page was never opened. Album
    /// rows are stamped with the album's name and every row with where it was queued from.
    func songs(for item: BrowseItem, known: [Song]) async -> Result<[Song], BrowseSongsError> {
        let songs: [Song]
        if !known.isEmpty {
            songs = known
        } else if let local = service.localSongs(item.browseId) {
            guard !local.isEmpty else { return .failure(.message(L10n.noTracksHere)) }
            songs = local
        } else if LocalBrowseID.isLocal(item.browseId) {
            return .failure(.message(L10n.noTracksHere))
        } else {
            do {
                songs = try await service.allSongs(item.browseId).withArtwork(item.thumbnailUrl)
            } catch {
                let message = error.localizedDescription
                return .failure(.message(message.isEmpty ? L10n.couldntLoadTracks : message))
            }
        }
        return .success(songs.map { song in
            var stamped = song
            if item.type == .album, stamped.albumName == nil { stamped.albumName = item.title }
            stamped.playbackSource = item.title
            stamped.playbackSourceType = .browse
            stamped.playbackSourceId = item.browseId
            return stamped
        })
    }

    enum BrowseSongsError: Error, Equatable {
        case message(String)

        var text: String {
            switch self {
            case .message(let text): return text
            }
        }
    }

    /// Queues a whole release for download, filed under the release (MainActivity's
    /// `startDownload` with a `DownloadTarget`). The release's cover is stamped onto any row that
    /// has none: an album bills its artwork once, in the header, and a row saved without one is a
    /// file with no cover forever.
    func downloadAll(_ songs: [Song], item: BrowseItem) {
        let rows = songs.withArtwork(item.thumbnailUrl)
        let target = item.type == .artist ? nil : DownloadTarget(
            id: item.browseId, title: item.title, subtitle: item.subtitle,
            thumbnailUrl: item.thumbnailUrl, playlist: item.type == .playlist
        )
        enqueueDownloads(rows, target)
    }

    /// One track (the song menu's Download row).
    func download(_ song: Song) {
        enqueueDownloads([song], nil)
    }
}

extension AppRoute {
    /// The browse id a page route shows, for closing a deleted playlist's page.
    var browseId: String? {
        switch self {
        case .album(let id, _), .playlist(let id, _), .artist(let id, _): return id
        default: return nil
        }
    }
}
