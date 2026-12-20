import BitChordCore
import Foundation
import InnerTube
import Observation
import SwiftUI

/// The three Top Charts sections displayed in the Explore -> 熱門排行榜 hub.
enum ChartSectionID: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case featured
    case dailyWeekly
    case regionalRising

    var id: String { rawValue }

    var localizedTitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .featured: return zh ? "精選排行榜" : "Featured Charts"
        case .dailyWeekly: return zh ? "每日與每週歌曲榜" : "Daily & Weekly Song Charts"
        case .regionalRising: return zh ? "日韓與飆升榜" : "Japan, Korea & Trending"
        }
    }

    var localizedSubtitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .featured: return zh ? "即時掌握台灣與全球每週最熱音樂" : "Most-played weekly hits in Taiwan & worldwide"
        case .dailyWeekly: return zh ? "每日動態更新・Top 50 與華語金曲" : "Daily Top 50 & Mandopop favourites"
        case .regionalRising: return zh ? "日韓最新熱播與全球急速竄升單曲" : "Japan & Korea hits plus global movers"
        }
    }
}

/// The 8 chart slots across the 3 Top Charts sections.
enum ChartSlotID: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    // 精選排行榜
    case twWeekly
    case globalWeekly
    // 每日與每週歌曲榜
    case twTop50
    case globalTop50
    case mandopopHits
    // 日韓與飆升榜
    case japanChart
    case koreaChart
    case globalRising

    var id: String { rawValue }

    var section: ChartSectionID {
        switch self {
        case .twWeekly, .globalWeekly: return .featured
        case .twTop50, .globalTop50, .mandopopHits: return .dailyWeekly
        case .japanChart, .koreaChart, .globalRising: return .regionalRising
        }
    }

    var localizedTitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .twWeekly: return zh ? "台灣週榜" : "Taiwan Weekly"
        case .globalWeekly: return zh ? "全球週榜" : "Global Weekly"
        case .twTop50: return zh ? "台灣 Top 50" : "Taiwan Top 50"
        case .globalTop50: return zh ? "全球 Top 50" : "Global Top 50"
        case .mandopopHits: return zh ? "華語熱門金曲" : "Mandopop Top Hits"
        case .japanChart: return zh ? "日本榜" : "Japan Chart"
        case .koreaChart: return zh ? "韓國榜" : "Korea Chart"
        case .globalRising: return zh ? "全球飆升榜" : "Global Trending"
        }
    }

    var localizedSubtitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .twWeekly: return zh ? "台灣每週熱門百大精選" : "Taiwan's biggest weekly hits"
        case .globalWeekly: return zh ? "全球每週最受歡迎歌曲" : "Worldwide weekly top chart"
        case .twTop50: return zh ? "台灣本日熱播前 50 名" : "Daily Top 50 in Taiwan"
        case .globalTop50: return zh ? "全球本日熱播前 50 名" : "Daily Top 50 worldwide"
        case .mandopopHits: return zh ? "華語流行即時人氣金曲" : "Top Mandopop hits right now"
        case .japanChart: return zh ? "日本即時熱門音樂榜" : "Top songs & hits in Japan"
        case .koreaChart: return zh ? "韓國即時熱門音樂榜" : "Top songs & hits in South Korea"
        case .globalRising: return zh ? "全球最新發燒與飆升單曲" : "Fastest-rising tracks globally"
        }
    }

    var regionBadge: String {
        switch self {
        case .twWeekly, .twTop50: return "TW"
        case .globalWeekly, .globalTop50: return "GLOBAL"
        case .mandopopHits: return "華語"
        case .japanChart: return "JP"
        case .koreaChart: return "KR"
        case .globalRising: return "TRENDING"
        }
    }

    var trackLimit: Int {
        switch self {
        case .twTop50, .globalTop50, .mandopopHits: return 50
        case .globalRising: return 50
        case .twWeekly, .globalWeekly, .japanChart, .koreaChart: return 100
        }
    }

    /// Rich dark-compatible accent gradient pair for each chart card.
    var gradientColors: [Color] {
        switch self {
        case .twWeekly:
            return [Color(red: 0.86, green: 0.14, blue: 0.34), Color(red: 0.32, green: 0.08, blue: 0.24)]
        case .globalWeekly:
            return [Color(red: 0.24, green: 0.34, blue: 0.88), Color(red: 0.12, green: 0.14, blue: 0.38)]
        case .twTop50:
            return [Color(red: 0.90, green: 0.32, blue: 0.16), Color(red: 0.36, green: 0.12, blue: 0.10)]
        case .globalTop50:
            return [Color(red: 0.10, green: 0.54, blue: 0.72), Color(red: 0.07, green: 0.20, blue: 0.34)]
        case .mandopopHits:
            return [Color(red: 0.76, green: 0.20, blue: 0.44), Color(red: 0.28, green: 0.10, blue: 0.24)]
        case .japanChart:
            return [Color(red: 0.82, green: 0.22, blue: 0.46), Color(red: 0.26, green: 0.10, blue: 0.22)]
        case .koreaChart:
            return [Color(red: 0.48, green: 0.24, blue: 0.86), Color(red: 0.18, green: 0.10, blue: 0.36)]
        case .globalRising:
            return [Color(red: 0.14, green: 0.64, blue: 0.48), Color(red: 0.08, green: 0.24, blue: 0.22)]
        }
    }
}

/// Serializable chart card metadata passed into `AppRoute.chartDetail`.
struct ChartDescriptor: Codable, Hashable, Sendable, Identifiable {
    let id: ChartSlotID
    let browseId: String?
    let thumbnailUrl: String?
    let sourceTitle: String?
    let seedTracks: [InnerTubeParser.RankedChartTrack]

    var section: ChartSectionID { id.section }
    var title: String { id.localizedTitle }
    var subtitle: String { id.localizedSubtitle }
    var trackLimit: Int { id.trackLimit }
}

/// Multi-hour cached store for YouTube Music's live `FEmusic_charts` data across TW, Global (`ZZ`),
/// JP, KR, Mandopop, and Global Trending. Every region fetches independently so a single region
/// outage never breaks or crashes the Charts experience.
@MainActor
@Observable
final class ChartsStore {
    static let shared = ChartsStore()

    /// 4-hour local cache TTL to balance live freshness with fast tab revisits and low API load.
    static let cacheTTL: TimeInterval = 4 * 60 * 60

    private struct HubCachePayload: Codable {
        let fetchedAt: Date
        let languageTag: String
        let charts: [ChartDescriptor]
    }

    private struct TracksCacheEntry: Codable {
        let fetchedAt: Date
        let tracks: [InnerTubeParser.RankedChartTrack]
    }

    private(set) var charts: [ChartDescriptor] = []
    private(set) var isLoading = false
    private(set) var lastError: String?
    private(set) var lastUpdated: Date?
    private(set) var tracksBySlot: [ChartSlotID: [InnerTubeParser.RankedChartTrack]] = [:]
    private(set) var loadingSlots: Set<ChartSlotID> = []

    @ObservationIgnored private var tracksFetchedAt: [ChartSlotID: Date] = [:]
    @ObservationIgnored private var cachedLanguageTag: String?
    @ObservationIgnored private var activeHubTask: Task<Void, Never>?
    @ObservationIgnored private var activeSlotTasks: [ChartSlotID: Task<[InnerTubeParser.RankedChartTrack], Never>] = [:]

    private init() {
        restoreHubCache()
        restoreTracksCache()
    }

    func charts(in section: ChartSectionID) -> [ChartDescriptor] {
        charts.filter { $0.section == section }
    }

    func loadHubIfNeeded(repository: YTMusicRepository, force: Bool = false) async {
        let now = Date()
        let langTag = LanguageBundle.isTraditionalChinese ? "zh-TW" : LanguageBundle.locale.identifier

        if !force,
           !charts.isEmpty,
           cachedLanguageTag == langTag,
           let lastUpdated,
           now.timeIntervalSince(lastUpdated) < Self.cacheTTL {
            return
        }

        if let running = activeHubTask {
            await running.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoading = self.charts.isEmpty
            self.lastError = nil
            defer {
                self.isLoading = false
                self.activeHubTask = nil
            }

            let resolved = await Self.fetchAllCharts(repository: repository)
            guard !Task.isCancelled else { return }

            if !resolved.isEmpty {
                self.charts = resolved
                self.lastUpdated = now
                self.cachedLanguageTag = langTag
                self.persistHubCache(HubCachePayload(fetchedAt: now, languageTag: langTag, charts: resolved))

                // Seed tracks cache for any chart that already returned inline ranked tracks from FEmusic_charts.
                var seededTracks = false
                for chart in resolved where !chart.seedTracks.isEmpty {
                    if self.tracksBySlot[chart.id]?.isEmpty ?? true {
                        self.tracksBySlot[chart.id] = Array(chart.seedTracks.prefix(chart.trackLimit))
                        self.tracksFetchedAt[chart.id] = now
                        seededTracks = true
                    }
                }
                if seededTracks {
                    self.persistTracksCache()
                }
            } else if self.charts.isEmpty {
                self.lastError = LanguageBundle.isTraditionalChinese
                    ? "目前無法載入排行榜資料，請稍後重試。"
                    : "Unable to load charts right now. Please try again."
            }
        }
        activeHubTask = task
        await task.value
    }

    /// Loads (or returns cached) ranked tracks for a single chart, falling back cleanly to
    /// inline seed tracks or stale cache if the live playlist request fails.
    @discardableResult
    func loadTracks(
        for chart: ChartDescriptor,
        repository: YTMusicRepository,
        force: Bool = false
    ) async -> [InnerTubeParser.RankedChartTrack] {
        let now = Date()
        if !force,
           let existing = tracksBySlot[chart.id],
           !existing.isEmpty,
           let fetchedAt = tracksFetchedAt[chart.id],
           now.timeIntervalSince(fetchedAt) < Self.cacheTTL {
            return existing
        }

        if let running = activeSlotTasks[chart.id] {
            return await running.value
        }

        let task = Task<[InnerTubeParser.RankedChartTrack], Never> { @MainActor [weak self] in
            guard let self else { return chart.seedTracks }
            self.loadingSlots.insert(chart.id)
            defer {
                self.loadingSlots.remove(chart.id)
                self.activeSlotTasks[chart.id] = nil
            }

            var fetchedSongs: [Song] = []
            if let browseId = chart.browseId, !browseId.isEmpty {
                if let page = try? await repository.browseSongs(browseId: browseId), !page.songs.isEmpty {
                    fetchedSongs = page.songs
                }
            }

            // Fallback: if browseId failed or yielded nothing, use seedTracks or a targeted search.
            var ranked: [InnerTubeParser.RankedChartTrack]
            if !fetchedSongs.isEmpty {
                let deduped = Self.dedupeSongs(fetchedSongs)
                ranked = deduped.prefix(chart.trackLimit).enumerated().map { idx, song in
                    InnerTubeParser.RankedChartTrack(rank: idx + 1, song: song)
                }
            } else if !chart.seedTracks.isEmpty {
                ranked = Array(chart.seedTracks.prefix(chart.trackLimit))
            } else if let fallbackSongs = await Self.searchFallbackSongs(for: chart.id, repository: repository),
                      !fallbackSongs.isEmpty {
                ranked = fallbackSongs.prefix(chart.trackLimit).enumerated().map { idx, song in
                    InnerTubeParser.RankedChartTrack(rank: idx + 1, song: song)
                }
            } else {
                return self.tracksBySlot[chart.id] ?? []
            }

            guard !Task.isCancelled else { return self.tracksBySlot[chart.id] ?? ranked }
            if !ranked.isEmpty {
                self.tracksBySlot[chart.id] = ranked
                self.tracksFetchedAt[chart.id] = now
                self.persistTracksCache()
            }
            return ranked
        }
        activeSlotTasks[chart.id] = task
        return await task.value
    }

    // MARK: - Live fetching & regional fault tolerance

    private enum FetchPiece: Sendable {
        case region(String, InnerTubeParser.ChartPage?)
        case mandopop(browseId: String?, thumbnailUrl: String?, sourceTitle: String?, fallbackSongs: [Song])
        case globalRisingFallback(browseId: String?, thumbnailUrl: String?, sourceTitle: String?, fallbackSongs: [Song])
    }

    private nonisolated static func fetchAllCharts(repository: YTMusicRepository) async -> [ChartDescriptor] {
        var regionPages: [String: InnerTubeParser.ChartPage] = [:]
        var mandopopData: (browseId: String?, thumbnailUrl: String?, sourceTitle: String?, songs: [Song])?
        var risingFallback: (browseId: String?, thumbnailUrl: String?, sourceTitle: String?, songs: [Song])?

        await withTaskGroup(of: FetchPiece.self) { group in
            for code in ["TW", "ZZ", "JP", "KR"] {
                group.addTask {
                    let page = try? await repository.charts(countryCode: code)
                    return .region(code, page)
                }
            }
            group.addTask {
                let found = await searchChartPlaylist(
                    queries: ["華語熱門金曲 排行榜", "Mandopop Top Hits", "華語流行 熱門歌單"],
                    repository: repository
                )
                return .mandopop(
                    browseId: found.browseId,
                    thumbnailUrl: found.thumbnailUrl,
                    sourceTitle: found.title,
                    fallbackSongs: found.fallbackSongs
                )
            }
            group.addTask {
                let found = await searchChartPlaylist(
                    queries: ["Global Trending Songs", "Viral 50 Global", "Top Trending Music Worldwide"],
                    repository: repository
                )
                return .globalRisingFallback(
                    browseId: found.browseId,
                    thumbnailUrl: found.thumbnailUrl,
                    sourceTitle: found.title,
                    fallbackSongs: found.fallbackSongs
                )
            }

            for await piece in group {
                switch piece {
                case .region(let code, let page):
                    if let page { regionPages[code] = page }
                case .mandopop(let bid, let thumb, let title, let songs):
                    mandopopData = (bid, thumb, title, songs)
                case .globalRisingFallback(let bid, let thumb, let title, let songs):
                    risingFallback = (bid, thumb, title, songs)
                }
            }
        }

        var descriptors: [ChartDescriptor] = []

        // 1. 精選排行榜: 台灣週榜, 全球週榜
        if let tw = regionPages["TW"], let card = buildDescriptor(slot: .twWeekly, from: tw, preference: .weekly) {
            descriptors.append(card)
        }
        if let zz = regionPages["ZZ"], let card = buildDescriptor(slot: .globalWeekly, from: zz, preference: .weekly) {
            descriptors.append(card)
        }

        // 2. 每日與每週歌曲榜: 台灣 Top 50, 全球 Top 50, 華語熱門金曲
        if let tw = regionPages["TW"], let card = buildDescriptor(slot: .twTop50, from: tw, preference: .daily) {
            descriptors.append(card)
        }
        if let zz = regionPages["ZZ"], let card = buildDescriptor(slot: .globalTop50, from: zz, preference: .daily) {
            descriptors.append(card)
        }
        if let mando = mandopopData, mando.browseId != nil || !mando.songs.isEmpty {
            let seeds = mando.songs.prefix(50).enumerated().map { InnerTubeParser.RankedChartTrack(rank: $0 + 1, song: $1) }
            descriptors.append(ChartDescriptor(
                id: .mandopopHits,
                browseId: mando.browseId,
                thumbnailUrl: mando.thumbnailUrl ?? seeds.first?.song.thumbnailUrl,
                sourceTitle: mando.sourceTitle,
                seedTracks: seeds
            ))
        }

        // 3. 日韓與飆升榜: 日本榜, 韓國榜, 全球飆升榜
        if let jp = regionPages["JP"], let card = buildDescriptor(slot: .japanChart, from: jp, preference: .weekly) {
            descriptors.append(card)
        }
        if let kr = regionPages["KR"], let card = buildDescriptor(slot: .koreaChart, from: kr, preference: .weekly) {
            descriptors.append(card)
        }
        if let zz = regionPages["ZZ"], let trendingCard = buildDescriptor(slot: .globalRising, from: zz, preference: .trendingStrict) {
            descriptors.append(trendingCard)
        } else if let fallback = risingFallback, fallback.browseId != nil || !fallback.songs.isEmpty {
            let seeds = fallback.songs.prefix(50).enumerated().map { InnerTubeParser.RankedChartTrack(rank: $0 + 1, song: $1) }
            descriptors.append(ChartDescriptor(
                id: .globalRising,
                browseId: fallback.browseId,
                thumbnailUrl: fallback.thumbnailUrl ?? seeds.first?.song.thumbnailUrl,
                sourceTitle: fallback.sourceTitle,
                seedTracks: seeds
            ))
        } else if let tw = regionPages["TW"], let trendingCard = buildDescriptor(slot: .globalRising, from: tw, preference: .trendingStrict) {
            descriptors.append(trendingCard)
        }

        return descriptors
    }

    private enum PlaylistPreference {
        case weekly
        case daily
        case trendingStrict
    }

    private nonisolated static func buildDescriptor(
        slot: ChartSlotID,
        from page: InnerTubeParser.ChartPage,
        preference: PlaylistPreference
    ) -> ChartDescriptor? {
        func isLive(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            let low = entry.title.lowercased()
            return low.contains("live performance") || low.contains("現場表演") || low.contains("ライブ")
        }
        func isDaily(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            let low = entry.title.lowercased()
            return low.contains("daily") || low.contains("本日") || low.contains("每日") || low.contains("デイリー")
        }
        func isTrending(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            let low = entry.title.lowercased()
            return low.contains("trending") || low.contains("發燒") || low.contains("飆升") || low.contains("急上昇") || low.contains("viral")
        }
        func isTop100(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            let low = entry.title.lowercased()
            return low.contains("top 100") || low.contains("百大熱門音樂") || low.contains("top songs") || low.contains("熱門歌曲")
        }

        let nonLive = page.playlists.filter { !isLive($0) }
        let pool = nonLive.isEmpty ? page.playlists : nonLive

        let picked: InnerTubeParser.ChartPlaylistEntry?
        let seedTracks: [InnerTubeParser.RankedChartTrack]
        let fallbackBrowseId: String?

        switch preference {
        case .weekly:
            picked = pool.first(where: { isTop100($0) && !isDaily($0) && !isTrending($0) })
                ?? pool.first(where: { !isDaily($0) && !isTrending($0) })
                ?? pool.first
            seedTracks = page.topSongs
            fallbackBrowseId = page.topSongsBrowseId
        case .daily:
            picked = pool.first(where: isDaily)
                ?? pool.first(where: { isTop100($0) && !isTrending($0) })
                ?? pool.first
            seedTracks = page.topSongs
            fallbackBrowseId = page.topSongsBrowseId
        case .trendingStrict:
            picked = pool.first(where: isTrending)
            seedTracks = page.trendingSongs
            fallbackBrowseId = page.trendingBrowseId
            if picked == nil && fallbackBrowseId == nil && seedTracks.isEmpty {
                return nil
            }
        }

        let browseId = picked?.browseId ?? fallbackBrowseId
        guard browseId != nil || !seedTracks.isEmpty else { return nil }
        let thumb = picked?.thumbnailUrl ?? seedTracks.first?.song.thumbnailUrl
        return ChartDescriptor(
            id: slot,
            browseId: browseId,
            thumbnailUrl: thumb,
            sourceTitle: picked?.title,
            seedTracks: Array(seedTracks.prefix(slot.trackLimit))
        )
    }

    private nonisolated static func searchChartPlaylist(
        queries: [String],
        repository: YTMusicRepository
    ) async -> (browseId: String?, thumbnailUrl: String?, title: String?, fallbackSongs: [Song]) {
        for query in queries {
            if let results = try? await repository.search(query: query, filter: .playlists) {
                for row in results {
                    if case .browse(let item) = row,
                       item.type == .playlist || item.browseId.hasPrefix("VL") {
                        return (item.browseId, item.thumbnailUrl, item.title, [])
                    }
                }
            }
        }
        if let firstQuery = queries.first,
           let songRows = try? await repository.search(query: firstQuery, filter: .songs) {
            let songs = songRows.compactMap(\.song).filter { !$0.isVideo }
            return (nil, songs.first?.thumbnailUrl, firstQuery, dedupeSongs(songs))
        }
        return (nil, nil, nil, [])
    }

    private nonisolated static func searchFallbackSongs(for slot: ChartSlotID, repository: YTMusicRepository) async -> [Song]? {
        let query: String
        switch slot {
        case .twWeekly, .twTop50: query = "台灣熱門排行榜歌曲"
        case .globalWeekly, .globalTop50: query = "Global Top 50 hits"
        case .mandopopHits: query = "華語熱門流行金曲"
        case .japanChart: query = "J-Pop Top Hits Japan"
        case .koreaChart: query = "K-Pop Top Hits Korea"
        case .globalRising: query = "Trending songs worldwide"
        }
        guard let rows = try? await repository.search(query: query, filter: .songs) else { return nil }
        return dedupeSongs(rows.compactMap(\.song).filter { !$0.isVideo })
    }

    private nonisolated static func dedupeSongs(_ songs: [Song]) -> [Song] {
        var seen: Set<String> = []
        return songs.filter { seen.insert($0.videoId).inserted }
    }

    // MARK: - Local disk cache (4h TTL)

    private static var hubCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("bitchord_charts_hub_v1.json")
    }

    private static var tracksCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("bitchord_chart_tracks_v1.json")
    }

    private func restoreHubCache() {
        guard let url = Self.hubCacheURL,
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(HubCachePayload.self, from: data),
              !payload.charts.isEmpty else {
            return
        }
        charts = payload.charts
        lastUpdated = payload.fetchedAt
        cachedLanguageTag = payload.languageTag
    }

    private func persistHubCache(_ payload: HubCachePayload) {
        guard let url = Self.hubCacheURL,
              let data = try? JSONEncoder().encode(payload) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private func restoreTracksCache() {
        guard let url = Self.tracksCacheURL,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: TracksCacheEntry].self, from: data) else {
            return
        }
        for (key, entry) in decoded {
            guard let slot = ChartSlotID(rawValue: key), !entry.tracks.isEmpty else { continue }
            tracksBySlot[slot] = entry.tracks
            tracksFetchedAt[slot] = entry.fetchedAt
        }
    }

    private func persistTracksCache() {
        guard let url = Self.tracksCacheURL else { return }
        var dict: [String: TracksCacheEntry] = [:]
        for (slot, tracks) in tracksBySlot where !tracks.isEmpty {
            dict[slot.rawValue] = TracksCacheEntry(
                fetchedAt: tracksFetchedAt[slot] ?? Date(),
                tracks: tracks
            )
        }
        guard let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
