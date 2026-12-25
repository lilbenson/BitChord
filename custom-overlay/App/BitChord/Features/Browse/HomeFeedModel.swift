import BitChordCore
import Foundation
import InnerTube
import os

private let homeFeedLog = Logger(subsystem: "com.music.bitchord", category: "HomeFeed")

/// Snapshot of the signed-in user's subscriptions, library artists, and listening history used to
/// personalize "Albums & singles" and "New albums & singles" on Home.
struct HomePersonalizationContext: Sendable {
    struct ArtistSeed: Sendable {
        let normalizedName: String
        let displayName: String
        let channelId: String?
        let isSubscribed: Bool
        let inLibrary: Bool
        let playCount: Int
    }

    let subscribedNames: Set<String>
    let subscribedChannelIds: Set<String>
    let libraryArtistNames: Set<String>
    let artistPlayCounts: [String: Int]
    let rankedArtists: [ArtistSeed]

    var isEmpty: Bool {
        subscribedNames.isEmpty && libraryArtistNames.isEmpty && artistPlayCounts.isEmpty
    }

    var fingerprint: String {
        let subCount = subscribedNames.count
        let libCount = libraryArtistNames.count
        let histCount = artistPlayCounts.count
        let topNames = rankedArtists.prefix(6).map(\.normalizedName).joined(separator: ",")
        return "\(subCount)|\(libCount)|\(histCount)|\(topNames)"
    }

    static func normalizeArtist(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return "" }
        let separators = [",", "&", " feat. ", " ft. ", " featuring ", " x ", "、", "/", " • ", " · "]
        var primary = folded
        for sep in separators {
            if let range = primary.range(of: sep) {
                let head = String(primary[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty { primary = head }
            }
        }
        return primary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func channelId(from browseId: String?) -> String? {
        guard let raw = browseId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("MPLA") {
            let stripped = String(raw.dropFirst(4))
            return stripped.hasPrefix("UC") ? stripped : nil
        }
        if raw.hasPrefix("UC") { return raw }
        return nil
    }

    /// Builds a personalization profile from library shelves, listening history, and Home Recents.
    static func build(
        library: LibraryPage?,
        history: [Song],
        recents: [ShelfItem]
    ) -> HomePersonalizationContext {
        var subscribedNames: Set<String> = []
        var subscribedIds: Set<String> = []
        var libraryNames: Set<String> = []
        var playCounts: [String: Int] = [:]
        var displayNames: [String: String] = [:]
        var channelIds: [String: String] = [:]

        func remember(_ rawName: String, channelId cid: String?) {
            let norm = normalizeArtist(rawName)
            guard !norm.isEmpty else { return }
            if displayNames[norm] == nil {
                displayNames[norm] = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if channelIds[norm] == nil, let cid {
                channelIds[norm] = cid
            }
        }

        if let library {
            for shelf in library.shelves {
                let lowerTitle = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if lowerTitle == "subscriptions" || lowerTitle == "訂閱內容" || lowerTitle == "已訂閱" {
                    for item in shelf.items {
                        let norm = normalizeArtist(item.title)
                        let cid = channelId(from: item.browseId)
                        if !norm.isEmpty { subscribedNames.insert(norm) }
                        if let cid { subscribedIds.insert(cid) }
                        remember(item.title, channelId: cid)
                    }
                } else if lowerTitle == "artists" || lowerTitle == "藝人" || lowerTitle == "歌手" {
                    for item in shelf.items {
                        let norm = normalizeArtist(item.title)
                        let cid = channelId(from: item.browseId)
                        if !norm.isEmpty { libraryNames.insert(norm) }
                        remember(item.title, channelId: cid)
                    }
                } else if lowerTitle == "albums" || lowerTitle == "專輯" {
                    for item in shelf.items {
                        for piece in item.subtitle.components(separatedBy: CharacterSet(charactersIn: "•·")) {
                            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                            let low = trimmed.lowercased()
                            if trimmed.isEmpty || DetailText.kindWords.contains(low) || (trimmed.count == 4 && trimmed.allSatisfy(\.isNumber)) {
                                continue
                            }
                            let norm = normalizeArtist(trimmed)
                            if !norm.isEmpty {
                                libraryNames.insert(norm)
                                remember(trimmed, channelId: nil)
                            }
                        }
                    }
                }
            }
        }

        for song in history {
            let norm = normalizeArtist(song.artist)
            guard !norm.isEmpty else { continue }
            playCounts[norm, default: 0] += 1
            remember(song.artist, channelId: channelId(from: song.artistId))
        }
        for item in recents {
            let norm = normalizeArtist(item.subtitle)
            guard !norm.isEmpty else { continue }
            playCounts[norm, default: 0] += 1
            remember(item.subtitle, channelId: nil)
        }

        let allKeys = subscribedNames.union(libraryNames).union(playCounts.keys)
        let ranked: [ArtistSeed] = allKeys.map { key in
            let cid = channelIds[key]
            let isSub = subscribedNames.contains(key) || (cid.map(subscribedIds.contains) ?? false)
            return ArtistSeed(
                normalizedName: key,
                displayName: displayNames[key] ?? key,
                channelId: cid,
                isSubscribed: isSub,
                inLibrary: libraryNames.contains(key),
                playCount: playCounts[key] ?? 0
            )
        }
        .sorted { a, b in
            if a.isSubscribed != b.isSubscribed { return a.isSubscribed }
            if a.playCount != b.playCount { return a.playCount > b.playCount }
            if a.inLibrary != b.inLibrary { return a.inLibrary }
            return a.displayName < b.displayName
        }

        return HomePersonalizationContext(
            subscribedNames: subscribedNames,
            subscribedChannelIds: subscribedIds,
            libraryArtistNames: libraryNames,
            artistPlayCounts: playCounts,
            rankedArtists: ranked
        )
    }

    /// Matches an album/single card against subscribed artists, library artists, or history artists.
    func matchAffinity(for item: ShelfItem) -> (isSubscribed: Bool, playCount: Int, inLibrary: Bool)? {
        let candidates = item.subtitle
            .components(separatedBy: CharacterSet(charactersIn: "•·,，"))
            .map(Self.normalizeArtist)
            .filter { !$0.isEmpty }
        var bestSub = false
        var bestPlays = 0
        var bestLib = false
        var matched = false
        for artist in candidates {
            let sub = subscribedNames.contains(artist)
            let plays = artistPlayCounts[artist] ?? 0
            let lib = libraryArtistNames.contains(artist)
            if sub || plays > 0 || lib {
                matched = true
                bestSub = bestSub || sub
                bestPlays = max(bestPlays, plays)
                bestLib = bestLib || lib
            }
        }
        return matched ? (bestSub, bestPlays, bestLib) : nil
    }
}

/// Home's feed (ports the home half of ui/MainViewModel.kt: `loadHome`, `refreshHome`,
/// `loadMoreHome`, `publishHomeShelves`).
///
/// The first page is a fan-out, each part published as it lands: YouTube Music's core feed, one
/// browse per supplement (New releases, Explore), and — signed in — "Recently played", which owns
/// the head of the page and has its own skeleton there. Shelves are de-duplicated by title across
/// all of them, and a newer load (or a different listener) makes every older answer harmless.
@MainActor
@Observable
final class HomeFeedModel {
    private(set) var state: LoadState<[HomeShelf]> = .loading
    /// Signed in and the history request is still out: Recents' skeleton leads the page.
    private(set) var recentlyPlayedLoading = false
    /// Pull to refresh in flight (the content stays up).
    private(set) var refreshing = false
    /// Whether the tail should show a loading shelf: a continuation page, or a first-page request
    /// still on its way (Android's `homeLoadingMore`).
    var loadingMore: Bool { pagingMore || pendingShelves > 0 }
    /// The listener the current feed belongs to; a change reloads.
    private(set) var loadedFor: String??
    /// The page each listener had when we left them, keyed by `listenerKey`, so switching back
    /// paints at once while the first page is fetched behind it (beyond Android, whose
    /// `ListenerSnapshot` has no home). The key is `loadedFor`, whose page is on screen, so one
    /// listener's shelves are never filed under another's. Signing out drops them all.
    private var snapshots: [String: [HomeShelf]] = [:]

    private(set) var continuation: String?
    private var pagingMore = false
    private var pendingShelves = 0
    private var seenTitles: Set<String> = []
    private var generation = 0
    private let supplementIds: [String]
    private nonisolated static let recentsFeedKey = "recents"
    /// Non-observable visibility tracker so scrolling shelves on/off screen never triggers
    /// `HomeScreen.body` re-evaluation mid-scroll.
    @ObservationIgnored private var visibleShelfKeys: Set<String> = []
    @ObservationIgnored private var loadMoreDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var personalizationTask: Task<Void, Never>?
    @ObservationIgnored private var personalizationFingerprint: String?
    @ObservationIgnored private var personalizationContext: HomePersonalizationContext?
    @ObservationIgnored private var personalizedReleaseItems: [ShelfItem] = []

    init(supplementIds: [String] = BrowseCatalogDefaults.homeSupplementBrowseIds) {
        self.supplementIds = supplementIds
    }

    nonisolated static func priority(_ shelf: HomeShelf) -> Int {
        if shelf.feedKey == recentsFeedKey { return 0 }
        if isMixedForYouShelf(shelf) { return 1 }
        if ["重溫舊愛", "再聽一次", "為你推薦", "Listen again", "Recommended for you", "Made for you"]
            .contains(where: { shelf.title.localizedCaseInsensitiveContains($0) }) { return 2 }
        return 3
    }

    // Use the displayed order for pagination too. A promoted mix must not trigger every page.
    nonisolated static func ordered(_ shelves: [HomeShelf]) -> [HomeShelf] {
        shelves.sorted { priority($0) < priority($1) }
    }

    /// Records shelf visibility without triggering SwiftUI invalidation, then schedules debounced
    /// tail pagination when near the bottom.
    func shelfAppeared(_ feedKey: String, catalog: BrowseCatalog) {
        visibleShelfKeys.insert(feedKey)
        scheduleLoadMoreIfNearEnd(catalog)
    }

    func shelfDisappeared(_ feedKey: String) {
        visibleShelfKeys.remove(feedKey)
    }

    func resetVisibility() {
        visibleShelfKeys.removeAll()
        loadMoreDebounceTask?.cancel()
        loadMoreDebounceTask = nil
    }

    /// Debounced pagination trigger (180 ms) with in-flight lock to prevent repeated paging while
    /// fast-scrolling near the bottom of Home.
    func scheduleLoadMoreIfNearEnd(_ catalog: BrowseCatalog) {
        guard !loadingMore, continuation != nil, let shelves = state.value else { return }
        guard Self.ordered(shelves).suffix(3).contains(where: { visibleShelfKeys.contains($0.feedKey) }) else { return }
        loadMoreDebounceTask?.cancel()
        let mine = generation
        loadMoreDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            guard !self.loadingMore, self.continuation != nil, let latest = self.state.value else { return }
            guard Self.ordered(latest).suffix(3).contains(where: { self.visibleShelfKeys.contains($0.feedKey) }) else { return }
            await self.loadMore(catalog)
        }
    }

    /// Aggregates latest albums & singles from the user's subscribed/followed creators and most-played
    /// library/history artists, ranking strictly by Subscription > Listening Frequency > Release Recency
    /// and replacing generic chart shelves ("Albums & singles" / "New albums & singles").
    func updatePersonalization(
        library: LibraryPage?,
        history: [Song],
        repository: YTMusicRepository,
        signedIn: Bool
    ) {
        guard signedIn else {
            personalizationTask?.cancel()
            personalizationContext = nil
            personalizationFingerprint = nil
            personalizedReleaseItems = []
            return
        }
        let recentsItems = state.value?.first(where: { $0.feedKey == Self.recentsFeedKey })?.items ?? []
        let context = HomePersonalizationContext.build(library: library, history: history, recents: recentsItems)
        guard !context.isEmpty else { return }
        personalizationContext = context

        // Immediately filter any generic release shelf already on screen to drop unrelated noise.
        applyPersonalizationToCurrentShelves()

        let fp = context.fingerprint
        guard fp != personalizationFingerprint else { return }
        personalizationFingerprint = fp

        personalizationTask?.cancel()
        let mine = generation
        let seedArtists = Array(context.rankedArtists.filter { $0.channelId != nil }.prefix(8))
        guard !seedArtists.isEmpty else { return }

        personalizationTask = Task { [weak self] in
            let aggregated: [ShelfItem] = await withTaskGroup(
                of: (HomePersonalizationContext.ArtistSeed, [HomeShelf]).self
            ) { group in
                for artist in seedArtists {
                    guard let cid = artist.channelId else { continue }
                    group.addTask {
                        let sections = (try? await repository.artistReleases(browseId: cid)) ?? []
                        return (artist, sections)
                    }
                }
                var rawResults: [(HomePersonalizationContext.ArtistSeed, [HomeShelf])] = []
                for await pair in group {
                    rawResults.append(pair)
                }
                return await Task.detached(priority: .utility) {
                    Self.rankPersonalizedReleases(from: rawResults, limit: 20)
                }.value
            }
            guard !Task.isCancelled, let self, self.generation == mine, !aggregated.isEmpty else { return }
            self.personalizedReleaseItems = aggregated
            self.applyPersonalizationToCurrentShelves()
        }
    }

    private func applyPersonalizationToCurrentShelves() {
        guard let context = personalizationContext, var shelves = state.value, !shelves.isEmpty else { return }
        var changed = false
        var hasReleaseShelf = false

        for idx in shelves.indices {
            guard Self.isAlbumsOrNewReleasesShelf(shelves[idx].title) else { continue }
            hasReleaseShelf = true
            let filtered = Self.personalizeReleaseShelf(
                shelves[idx],
                context: context,
                personalizedItems: personalizedReleaseItems
            )
            if filtered.items != shelves[idx].items {
                shelves[idx] = filtered
                changed = true
            }
        }

        // Drop any release shelf that ended up completely empty (e.g., generic spam before artist fetches land).
        let beforeCount = shelves.count
        shelves.removeAll { Self.isAlbumsOrNewReleasesShelf($0.title) && $0.items.isEmpty }
        if shelves.count != beforeCount {
            changed = true
            hasReleaseShelf = shelves.contains { Self.isAlbumsOrNewReleasesShelf($0.title) }
        }

        // If personalized releases landed and no release shelf is currently mounted, insert one cleanly.
        if !hasReleaseShelf, !personalizedReleaseItems.isEmpty {
            let title = LanguageBundle.isTraditionalChinese ? "最新專輯和單曲" : "New albums & singles"
            let newShelf = HomeShelf(title: title, items: personalizedReleaseItems)
            let insertAt = min(shelves.count, shelves.first?.feedKey == Self.recentsFeedKey ? 2 : 1)
            shelves.insert(newShelf, at: insertAt)
            seenTitles.insert(newShelf.feedKey)
            changed = true
        }

        if changed {
            state = .success(shelves)
        }
    }

    /// Identifies YouTube's built-in "From your library / 你的媒體庫" shelf so HomeScreen never
    /// renders a second duplicate library section beneath our custom top "你的媒體庫" shelf.
    nonisolated static func isDuplicateLibraryShelf(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let known: Set<String> = [
            "from your library",
            "your library",
            "你的媒體庫",
            "您的媒體庫",
            "來自你的音樂庫",
            "來自你的媒體庫",
            "來自您的音樂庫",
            "來自您的媒體庫",
            "從你的媒體庫",
            "從您的媒體庫",
            "ライブラリから",
            "từ thư viện của bạn",
        ]
        if known.contains(lower) { return true }
        return ShelfLocalization.title(trimmed).caseInsensitiveCompare(L10n.shelfFromYourLibrary) == .orderedSame
    }

    nonisolated static func isAlbumsOrNewReleasesShelf(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " and ", with: " & ")
        return lower == "albums & singles"
            || lower == "new albums & singles"
            || lower == "new releases"
            || lower == "專輯和單曲"
            || lower == "最新專輯和單曲"
            || lower == "專輯與單曲"
            || lower == "最新專輯與單曲"
            || lower == "最新發行"
    }

    private nonisolated static func isArtistReleaseSection(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let releaseKeywords = ["album", "single", "ep", "release", "專輯", "單曲", "發行"]
        let excludedKeywords = ["video", "playlist", "fan", "live", "影片", "播放清單", "歌迷"]
        if excludedKeywords.contains(where: { lower.contains($0) }) { return false }
        return releaseKeywords.contains(where: { lower.contains($0) })
    }

    private nonisolated static func extractYear(from text: String) -> Int {
        for piece in text.components(separatedBy: CharacterSet.decimalDigits.inverted) {
            if piece.count == 4, let year = Int(piece), (1900...2099).contains(year) {
                return year
            }
        }
        return 0
    }

    private nonisolated static func rankPersonalizedReleases(
        from fetched: [(HomePersonalizationContext.ArtistSeed, [HomeShelf])],
        limit: Int
    ) -> [ShelfItem] {
        struct ScoredRelease {
            let item: ShelfItem
            let isSubscribed: Bool
            let playCount: Int
            let inLibrary: Bool
            let year: Int
            let recencyRank: Int
        }

        var byKey: [String: ScoredRelease] = [:]
        for (artist, sections) in fetched {
            for section in sections where isArtistReleaseSection(section.title) {
                for (index, rawItem) in section.items.prefix(4).enumerated() {
                    guard rawItem.browseId != nil || rawItem.videoId != nil else { continue }
                    let key = itemKey(rawItem)
                    let year = extractYear(from: rawItem.subtitle)
                    let subtitle: String
                    if rawItem.subtitle.localizedCaseInsensitiveContains(artist.displayName) {
                        subtitle = rawItem.subtitle
                    } else if rawItem.subtitle.isEmpty {
                        subtitle = artist.displayName
                    } else {
                        subtitle = "\(artist.displayName) • \(rawItem.subtitle)"
                    }
                    let enriched = ShelfItem(
                        title: rawItem.title,
                        subtitle: subtitle,
                        thumbnailUrl: rawItem.thumbnailUrl,
                        videoId: rawItem.videoId,
                        browseId: rawItem.browseId
                    )
                    let candidate = ScoredRelease(
                        item: enriched,
                        isSubscribed: artist.isSubscribed,
                        playCount: artist.playCount,
                        inLibrary: artist.inLibrary,
                        year: year,
                        recencyRank: index
                    )
                    if let existing = byKey[key] {
                        let betterSub = candidate.isSubscribed && !existing.isSubscribed
                        let betterPlays = candidate.isSubscribed == existing.isSubscribed && candidate.playCount > existing.playCount
                        if betterSub || betterPlays {
                            byKey[key] = candidate
                        }
                    } else {
                        byKey[key] = candidate
                    }
                }
            }
        }

        // Strict priority: Subscribed/Followed > Listening Frequency > Release Date (newest first).
        let sorted = byKey.values.sorted { a, b in
            if a.isSubscribed != b.isSubscribed { return a.isSubscribed }
            if a.playCount != b.playCount { return a.playCount > b.playCount }
            if a.inLibrary != b.inLibrary { return a.inLibrary }
            if a.year != b.year { return a.year > b.year }
            return a.recencyRank < b.recencyRank
        }
        return Array(sorted.prefix(limit).map(\.item))
    }

    private nonisolated static func personalizeReleaseShelf(
        _ shelf: HomeShelf,
        context: HomePersonalizationContext,
        personalizedItems: [ShelfItem]
    ) -> HomeShelf {
        var seen: Set<String> = []
        var merged: [ShelfItem] = []

        // 1. Personalized releases fetched directly from subscribed/followed and top-played artists.
        for item in personalizedItems {
            if seen.insert(itemKey(item)).inserted {
                merged.append(item)
            }
        }

        // 2. Keep items from YouTube's release shelf ONLY if they belong to the user's followed/library/history artists.
        let matchedFeedItems: [(item: ShelfItem, sub: Bool, plays: Int, lib: Bool, year: Int)] = shelf.items.compactMap { item in
            guard let affinity = context.matchAffinity(for: item) else { return nil }
            return (item, affinity.isSubscribed, affinity.playCount, affinity.inLibrary, extractYear(from: item.subtitle))
        }
        .sorted { a, b in
            if a.sub != b.sub { return a.sub }
            if a.plays != b.plays { return a.plays > b.plays }
            if a.lib != b.lib { return a.lib }
            return a.year > b.year
        }

        for entry in matchedFeedItems {
            if seen.insert(itemKey(entry.item)).inserted {
                merged.append(entry.item)
            }
        }

        var copy = shelf
        copy.items = Array(merged.prefix(20))
        return copy
    }

    /// Whether the feed was loaded for `listener` (nil = signed out).
    func isLoaded(for listener: String?) -> Bool { loadedFor == .some(listener) }

    /// The first page, from scratch: the page drops back to its skeleton, or, for a listener we
    /// switched away from, to the shelves they had then.
    func load(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        if listener == nil {
            snapshots.removeAll()
        } else if case .some(.some(let leaving)) = loadedFor, leaving != listener, let shelves = state.value {
            snapshots[leaving] = shelves
        }
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        let snapshot = listener.flatMap { snapshots.removeValue(forKey: $0) }
        state = snapshot.map { LoadState.success($0) } ?? .loading
        continuation = nil
        // Only what this load has published: a snapshot's shelves are stand-ins, each replaced in
        // place by its fresh copy as it lands, never a reason to drop that copy.
        seenTitles.removeAll()
        pagingMore = false
        // The snapshot's own Recents (or its lack of one) stands in for the skeleton.
        recentlyPlayedLoading = signedIn && snapshot == nil
        pendingShelves = 1 + supplementIds.count

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                defer { self.shelfRequestSettled(mine) }
                do {
                    let feed = try await catalog.home()
                    guard self.generation == mine else { return }
                    self.continuation = feed.continuation
                    self.publish(feed.shelves)
                } catch {
                    guard self.generation == mine, self.state.value == nil else { return }
                    if error is CancellationError { return }
                    self.state = .error(BrowseErrorText.friendly(error))
                }
            }
            if signedIn {
                group.addTask { @MainActor in
                    let recent = try? await catalog.homeRecentlyPlayed()
                    guard self.generation == mine else { return }
                    self.recentlyPlayedLoading = false
                    if let recent { self.publish([recent], prepend: true) }
                }
            }
            for browseId in supplementIds {
                group.addTask { @MainActor in
                    defer { self.shelfRequestSettled(mine) }
                    guard let shelves = try? await catalog.homeSupplement(browseId: browseId),
                          self.generation == mine else { return }
                    self.publish(shelves)
                }
            }
        }
        // Every request has answered: a snapshot shelf the fresh page didn't carry goes, so the
        // page ends as a load from scratch would have. If nothing was published (every request
        // failed or came back empty, which leaves a load from scratch on its skeleton or an error),
        // the listener's own shelves stay up instead.
        if snapshot != nil, generation == mine, !seenTitles.isEmpty, let shelves = state.value {
            state = .success(shelves.filter { seenTitles.contains($0.feedKey) })
        }
    }

    /// Pull to refresh: re-fetches the core feed, Recents, and supplements without blanking the page.
    ///
    /// The fetch runs in a task of its own, as Android's runs in `viewModelScope`. SwiftUI cancels
    /// the task `refreshable` hands us while the pull is still in flight, so fetching on that one
    /// failed every time ("home failed: cancelled") and the spinner dropped with nothing refreshed.
    func refresh(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        await Task { await fetchRefresh(catalog, listener: listener, signedIn: signedIn) }.value
    }

    private enum RefreshOutcome: Sendable {
        case core(Result<HomeFeed, Error>)
        case recents(HomeShelf?)
        case supplement(String, [HomeShelf])
    }

    private func fetchRefresh(_ catalog: BrowseCatalog, listener: String?, signedIn: Bool) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        pagingMore = false
        pendingShelves = 0

        let preservedRecents = signedIn
            ? state.value?.first(where: { $0.feedKey == Self.recentsFeedKey })
            : nil

        var coreLanded = false
        var coreFailure: Error?
        var freshRecents: HomeShelf?
        var recentsFinished = !signedIn
        var landedSupplements: [String: [HomeShelf]] = [:]

        await withTaskGroup(of: RefreshOutcome.self) { group in
            group.addTask {
                do {
                    return .core(.success(try await catalog.home()))
                } catch {
                    if !(error is CancellationError) {
                        homeFeedLog.error("Home refresh core fetch failed: \(error.localizedDescription, privacy: .public)")
                    }
                    return .core(.failure(error))
                }
            }
            if signedIn {
                group.addTask {
                    do {
                        return .recents(try await catalog.homeRecentlyPlayed())
                    } catch {
                        if !(error is CancellationError) {
                            homeFeedLog.error("Home refresh recents fetch failed: \(error.localizedDescription, privacy: .public)")
                        }
                        return .recents(nil)
                    }
                }
            }
            for browseId in supplementIds {
                group.addTask {
                    do {
                        return .supplement(browseId, try await catalog.homeSupplement(browseId: browseId))
                    } catch {
                        if !(error is CancellationError) {
                            homeFeedLog.error("Home refresh supplement \(browseId, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                        }
                        return .supplement(browseId, [])
                    }
                }
            }

            for await outcome in group {
                guard generation == mine, loadedFor == .some(listener) else { continue }
                switch outcome {
                case .core(.success(let feed)):
                    coreLanded = true
                    continuation = feed.continuation
                    seenTitles.removeAll()
                    var rebuilt: [HomeShelf] = []
                    // Keep Recents anchored at index 0 while homeRecentlyPlayed finishes to avoid layout jump.
                    if signedIn, let recents = freshRecents ?? (recentsFinished ? nil : preservedRecents) {
                        seenTitles.insert(recents.feedKey)
                        rebuilt.append(recents)
                    }
                    for shelf in feed.shelves {
                        appendUniqueShelf(shelf, to: &rebuilt)
                    }
                    for browseId in supplementIds {
                        if let extra = landedSupplements[browseId] {
                            for shelf in extra {
                                appendUniqueShelf(shelf, to: &rebuilt)
                            }
                        }
                    }
                    if !rebuilt.isEmpty {
                        state = .success(rebuilt)
                    }
                case .core(.failure(let error)):
                    if !(error is CancellationError) {
                        coreFailure = error
                    }
                case .recents(let recent):
                    recentsFinished = true
                    if let recent {
                        freshRecents = recent
                        if coreLanded {
                            publish([recent], prepend: true)
                        } else if var existing = state.value {
                            existing.removeAll { $0.feedKey == recent.feedKey }
                            state = .success([recent] + existing)
                        }
                    } else if coreLanded, let existing = state.value {
                        // Drop stale Recents only after a successful empty history fetch if previously preserved.
                        state = .success(existing.filter { $0.feedKey != Self.recentsFeedKey })
                    }
                case .supplement(let browseId, let shelves):
                    landedSupplements[browseId] = shelves
                    if coreLanded {
                        publish(shelves)
                    }
                }
            }
        }

        guard generation == mine, loadedFor == .some(listener) else { return }
        if !coreLanded, state.value == nil, let coreFailure {
            state = .error(BrowseErrorText.friendly(coreFailure))
        }
    }

    /// The next page, as the list nears its end. A no-op while a page is in flight, once the feed
    /// is exhausted, or before the first page landed — `continuation` covers all three.
    func loadMore(_ catalog: BrowseCatalog) async {
        guard let token = continuation, !pagingMore else { return }
        let mine = generation
        pagingMore = true
        defer { if generation == mine { pagingMore = false } }
        guard let feed = try? await catalog.moreHome(token: token), generation == mine else { return }
        let currentSeen = seenTitles
        let currentPage = state.value ?? []
        let context = personalizationContext
        let personalized = personalizedReleaseItems

        // Offload shelf deduplication, overlap detection, and release filtering off MainActor.
        let computed: (added: [HomeShelf], newSeen: Set<String>) = await Task.detached(priority: .utility) {
            let existing = currentPage.filter { currentSeen.contains($0.feedKey) }
            var published = existing
            var seen = currentSeen
            var added: [HomeShelf] = []
            for rawShelf in feed.shelves {
                var shelf = rawShelf
                if let context, Self.isAlbumsOrNewReleasesShelf(shelf.title) {
                    shelf = Self.personalizeReleaseShelf(shelf, context: context, personalizedItems: personalized)
                }
                guard let accepted = Self.filterShelf(shelf, against: published, seenTitles: &seen) else { continue }
                published.append(accepted)
                added.append(accepted)
            }
            return (added, seen)
        }.value

        guard generation == mine else { return }
        seenTitles.formUnion(computed.newSeen)
        // A page with nothing new means the feed has looped back on itself rather than run dry
        // with a token still attached: treat it as exhausted so scrolling can't spin here.
        continuation = computed.added.isEmpty ? nil : feed.continuation
        if !computed.added.isEmpty { state = .success((state.value ?? []) + computed.added) }
    }

    private func shelfRequestSettled(_ mine: Int) {
        guard generation == mine else { return }
        pendingShelves = max(0, pendingShelves - 1)
    }

    /// `publishHomeShelves`: appends unseen shelves; a prepended shelf (Recents) replaces any shelf
    /// of the same title, since YouTube's core home can carry a stale "Recently played" of its own.
    /// An unseen shelf whose title is already on the page is a snapshot's stand-in: it is replaced
    /// where it stands, so the core feed, the supplements and Recents can land in any order over a
    /// snapshot without one of them dropping or doubling another's shelves.
    private func publish(_ shelves: [HomeShelf], prepend: Bool = false) {
        var page = state.value ?? []
        if prepend {
            let clean = shelves.map(Self.dedupedItems)
            let replacing = Set(clean.map(\.feedKey))
            seenTitles.formUnion(replacing)
            state = .success(clean + page.filter { !replacing.contains($0.feedKey) })
            return
        }
        var published = page.filter { seenTitles.contains($0.feedKey) }
        var added: [HomeShelf] = []
        for shelf in shelves {
            guard let accepted = acceptShelf(shelf, against: published) else { continue }
            published.append(accepted)
            added.append(accepted)
        }
        guard !added.isEmpty else { return }
        for shelf in added {
            if let index = page.firstIndex(where: { $0.feedKey == shelf.feedKey }) {
                page[index] = shelf
            } else {
                page.append(shelf)
            }
        }
        state = .success(page)
    }

    private func appendUniqueShelf(_ shelf: HomeShelf, to target: inout [HomeShelf]) {
        guard let accepted = acceptShelf(shelf, against: target) else { return }
        target.append(accepted)
    }

    /// Drops duplicate items inside a shelf and skips shelves whose title or item set substantially
    /// overlaps one already accepted (e.g. `Albums & singles` vs `New albums & singles`), while
    /// never letting `Recents` suppress regular shelves.
    private func acceptShelf(_ shelf: HomeShelf, against existing: [HomeShelf]) -> HomeShelf? {
        var candidate = shelf
        if let context = personalizationContext, Self.isAlbumsOrNewReleasesShelf(candidate.title) {
            candidate = Self.personalizeReleaseShelf(
                candidate,
                context: context,
                personalizedItems: personalizedReleaseItems
            )
        }
        return Self.filterShelf(candidate, against: existing, seenTitles: &seenTitles)
    }

    private nonisolated static func filterShelf(_ shelf: HomeShelf, against existing: [HomeShelf], seenTitles: inout Set<String>) -> HomeShelf? {
        let cleaned = dedupedItems(shelf)
        guard !cleaned.items.isEmpty else { return nil }
        guard !seenTitles.contains(cleaned.feedKey) else { return nil }
        if cleaned.feedKey != recentsFeedKey {
            let candidateKeys = Set(cleaned.items.map(itemKey))
            let candidateTopic = canonicalShelfTopic(cleaned.title)
            let overlapsExisting = existing.contains { prior in
                guard prior.feedKey != recentsFeedKey else { return false }
                let priorKeys = Set(prior.items.map(itemKey))
                let overlap = candidateKeys.intersection(priorKeys).count
                guard overlap > 0 else { return false }
                let smaller = min(candidateKeys.count, priorKeys.count)
                if candidateTopic == canonicalShelfTopic(prior.title), candidateTopic == "albums & singles" {
                    return true
                }
                return overlap * 2 >= smaller
            }
            if overlapsExisting {
                seenTitles.insert(cleaned.feedKey)
                return nil
            }
        }
        seenTitles.insert(cleaned.feedKey)
        return cleaned
    }

    private nonisolated static func canonicalShelfTopic(_ title: String) -> String {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " and ", with: " & ")
        return lower.hasPrefix("new ") ? String(lower.dropFirst(4)) : lower
    }

    private nonisolated static func dedupedItems(_ shelf: HomeShelf) -> HomeShelf {
        var seen = Set<String>()
        var updated = shelf
        var items = shelf.items.filter { seen.insert(itemKey($0)).inserted }
        if isMixedForYouShelf(updated) {
            items = sortMixedForYouItems(items)
        }
        updated.items = items
        return updated
    }

    /// Detects YouTube Music's "為你推薦的合輯 / Mixed for you" shelf across languages so personal
    /// mixes (`My Mix 1`, `我的合輯 2`, …) always sort in natural ascending order (`1 -> 2 -> 3...`).
    nonisolated static func isMixedForYouShelf(_ shelf: HomeShelf) -> Bool {
        let trimmed = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        if lower == recentsFeedKey || isDuplicateLibraryShelf(trimmed) {
            return false
        }
        let knownTitles: Set<String> = [
            "mixed for you",
            "mixes for you",
            "your mixes",
            "daily mixes",
            "為你推薦的合輯",
            "為您推薦的合輯",
            "為你精選合輯",
            "為您精選合輯",
            "為你精選的合輯",
            "為你混音",
            "你的合輯",
            "您的合輯",
            "個人合輯",
            "專屬合輯",
            "为你推荐的合辑",
            "为您推荐的合辑",
            "为你精选合辑",
            "为你精选",
            "你的合辑",
            "ミックス",
            "あなたへのミックス",
            "danh rieng cho ban",
            "tuyen tap nhac danh cho ban",
            "mix pour vous",
            "mixes para ti",
            "mixes para voce",
            "fur dich gemixt",
            "mix per te",
        ]
        if knownTitles.contains(lower) {
            return true
        }
        let hasMixWordInHeading = lower.contains("合輯")
            || lower.contains("合辑")
            || lower.contains("mix")
            || lower.contains("ミックス")
        if hasMixWordInHeading {
            let numberedCount = shelf.items.reduce(0) { count, item in
                count + (extractMixNumber(from: item.title) != nil ? 1 : 0)
            }
            if numberedCount >= 2 { return true }
        }
        return false
    }

    /// Extracts the natural integer number (`1, 2, 3...`) from personal mix titles such as
    /// `"我的合輯 1"`, `"我的合輯 02"`, `"My Mix 1"`, `"My Mix 01"`, `"My Mix #3"`, or `"マイミックス 4"`,
    /// while ignoring unnumbered mixes (`"我的超級合輯"`, `"Discover Mix"`) and years/decades (`"90s Mix"`).
    nonisolated static func extractMixNumber(from rawTitle: String) -> Int? {
        let normalized = rawTitle
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        // 1. Trailing number pattern: `<mix-prefix>[spaces/#/-/(]<digits>[)]`
        var working = normalized
        let hadClosingParen = working.hasSuffix(")")
        if hadClosingParen {
            working.removeLast()
            working = working.trimmingCharacters(in: .whitespaces)
        }

        var digitChars: [Character] = []
        while let last = working.last, last.isASCII && last.isNumber {
            digitChars.append(last)
            working.removeLast()
        }

        if !digitChars.isEmpty {
            let digits = String(digitChars.reversed())
            if let value = Int(digits), (1...99).contains(value) {
                if hadClosingParen, working.hasSuffix("(") {
                    working.removeLast()
                }
                let prefix = working.trimmingCharacters(
                    in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#-–—:·•."))
                )
                if !prefix.isEmpty, isMixTitlePrefix(prefix) {
                    return value
                }
            }
        }

        // 2. Prefix pattern for titles carrying trailing suffixes (e.g. "My Mix 01 • ...", "我的合輯 2 - ..."):
        let knownPrefixes = [
            "我的合輯", "我的合辑", "個人合輯", "个人合辑", "合輯", "合辑",
            "my mix", "daily mix", "mix", "マイミックス", "ミックス",
            "tuyen tap nhac cua toi", "tuyen tap",
        ]
        for prefix in knownPrefixes where normalized.hasPrefix(prefix) {
            var rest = normalized.dropFirst(prefix.count)[...]
            while let first = rest.first, first == " " || first == "#" || first == "-" {
                rest.removeFirst()
            }
            var numStr = ""
            while let first = rest.first, first.isASCII && first.isNumber {
                numStr.append(first)
                rest.removeFirst()
            }
            guard !numStr.isEmpty, let value = Int(numStr), (1...99).contains(value) else { continue }
            if let next = rest.first, next.isLetter { continue }
            return value
        }

        return nil
    }

    private nonisolated static func isMixTitlePrefix(_ prefix: String) -> Bool {
        let mixTokens = [
            "合輯", "合辑", "精選", "精选", "混音",
            "mix", "ミックス", "tuyen tap", "campuran", "karisik", "miks", "микс",
        ]
        return mixTokens.contains { prefix.contains($0) }
    }

    /// Orders numbered personal mixes strictly ascending (`1 -> 2 -> 3 -> 4 -> 5 -> 6...`), keeping
    /// unnumbered mixes (`Supermix`, `Discover Mix`, `New Release Mix`, `Replay Mix`) stably after.
    nonisolated static func sortMixedForYouItems(_ items: [ShelfItem]) -> [ShelfItem] {
        guard items.count > 1 else { return items }
        let decorated = items.enumerated().map { index, item in
            (index: index, item: item, mixNumber: extractMixNumber(from: item.title))
        }
        guard decorated.contains(where: { $0.mixNumber != nil }) else { return items }
        return decorated.sorted { lhs, rhs in
            switch (lhs.mixNumber, rhs.mixNumber) {
            case let (l?, r?):
                if l != r { return l < r }
                return lhs.index < rhs.index
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.index < rhs.index
            }
        }.map(\.item)
    }

    private nonisolated static func itemKey(_ item: ShelfItem) -> String {
        if let videoId = item.videoId, !videoId.isEmpty { return "v:\(videoId)" }
        if let browseId = item.browseId, !browseId.isEmpty { return "b:\(browseId)" }
        return "t:\(item.title.lowercased())|\(item.subtitle.lowercased())"
    }
}
