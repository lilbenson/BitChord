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

    private struct HubCachePayload: Codable, Sendable {
        let fetchedAt: Date
        let languageTag: String
        let preferMusicOnly: Bool
        let charts: [ChartDescriptor]
    }

    private struct TracksCacheEntry: Codable, Sendable {
        let fetchedAt: Date
        let preferMusicOnly: Bool
        let tracks: [InnerTubeParser.RankedChartTrack]
    }

    private(set) var charts: [ChartDescriptor] = []
    private(set) var isLoading = false
    private(set) var lastError: String?
    private(set) var lastUpdated: Date?
    private(set) var tracksBySlot: [ChartSlotID: [InnerTubeParser.RankedChartTrack]] = [:]
    private(set) var loadingSlots: Set<ChartSlotID> = []

    @ObservationIgnored private var tracksFetchedAt: [ChartSlotID: Date] = [:]
    @ObservationIgnored private var tracksPreferMusicOnly: [ChartSlotID: Bool] = [:]
    @ObservationIgnored private var cachedLanguageTag: String?
    @ObservationIgnored private var cachedPreferMusicOnly: Bool?
    @ObservationIgnored private var activeHubTask: Task<Void, Never>?
    @ObservationIgnored private var activeSlotTasks: [ChartSlotID: Task<[InnerTubeParser.RankedChartTrack], Never>] = [:]
    @ObservationIgnored private var backgroundNormalizationTasks: [ChartSlotID: Task<Void, Never>] = [:]
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private static let diskQueue = DispatchQueue(label: "com.music.bitchord.charts.disk", qos: .utility)

    private init() {
        restoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.restoreCachesOffMain()
            self.restoreTask = nil
        }
    }

    func charts(in section: ChartSectionID) -> [ChartDescriptor] {
        charts.filter { $0.section == section }
    }

    func loadHubIfNeeded(
        repository: YTMusicRepository,
        preferMusicOnly: Bool? = nil,
        force: Bool = false
    ) async {
        await restoreTask?.value
        let preferMusicOnly = preferMusicOnly ?? AppSettings.shared.preferMusicOnly
        let now = Date()
        let langTag = LanguageBundle.isTraditionalChinese ? "zh-TW" : LanguageBundle.locale.identifier
        let modeChanged = cachedPreferMusicOnly != nil && cachedPreferMusicOnly != preferMusicOnly

        if !force,
           !modeChanged,
           !charts.isEmpty,
           cachedLanguageTag == langTag,
           cachedPreferMusicOnly == preferMusicOnly,
           let lastUpdated,
           now.timeIntervalSince(lastUpdated) < Self.cacheTTL {
            return
        }

        if modeChanged {
            // Mode toggled between pure Top Songs vs default charts: drop stale slot track caches
            // so chart details immediately reflect the newly selected chart source.
            activeHubTask?.cancel()
            activeHubTask = nil
            for task in activeSlotTasks.values { task.cancel() }
            activeSlotTasks.removeAll()
            for task in backgroundNormalizationTasks.values { task.cancel() }
            backgroundNormalizationTasks.removeAll()
            tracksBySlot.removeAll()
            tracksFetchedAt.removeAll()
            tracksPreferMusicOnly.removeAll()
        }

        if let running = activeHubTask {
            await running.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoading = self.charts.isEmpty || modeChanged
            self.lastError = nil
            defer {
                self.isLoading = false
                self.activeHubTask = nil
            }

            let resolved = await Self.fetchAllCharts(repository: repository, preferMusicOnly: preferMusicOnly)
            guard !Task.isCancelled else { return }

            if !resolved.isEmpty {
                self.charts = resolved
                self.lastUpdated = now
                self.cachedLanguageTag = langTag
                self.cachedPreferMusicOnly = preferMusicOnly
                self.persistHubCache(HubCachePayload(
                    fetchedAt: now,
                    languageTag: langTag,
                    preferMusicOnly: preferMusicOnly,
                    charts: resolved
                ))

                // Seed tracks cache for any chart that already returned inline ranked tracks from FEmusic_charts.
                var seededTracks = false
                for chart in resolved where !chart.seedTracks.isEmpty {
                    if self.tracksBySlot[chart.id]?.isEmpty ?? true {
                        self.tracksBySlot[chart.id] = Array(chart.seedTracks.prefix(chart.trackLimit))
                        self.tracksFetchedAt[chart.id] = now
                        self.tracksPreferMusicOnly[chart.id] = preferMusicOnly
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
    /// inline seed tracks or stale cache if the live playlist request fails. When `preferMusicOnly`
    /// is enabled, any MV entries still present in the chart are automatically mapped to their
    /// official Official Audio / ATV album tracks with 1:1 album covers.
    @discardableResult
    func loadTracks(
        for chart: ChartDescriptor,
        repository: YTMusicRepository,
        preferMusicOnly: Bool? = nil,
        force: Bool = false
    ) async -> [InnerTubeParser.RankedChartTrack] {
        await restoreTask?.value
        let preferMusicOnly = preferMusicOnly ?? AppSettings.shared.preferMusicOnly
        let now = Date()
        let modeMatches = tracksPreferMusicOnly[chart.id] == preferMusicOnly
        if !force,
           modeMatches,
           let existing = tracksBySlot[chart.id],
           !existing.isEmpty,
           let fetchedAt = tracksFetchedAt[chart.id],
           now.timeIntervalSince(fetchedAt) < Self.cacheTTL {
            return existing
        }

        if let running = activeSlotTasks[chart.id] {
            if !force && modeMatches {
                return await running.value
            }
            running.cancel()
            activeSlotTasks[chart.id] = nil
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

            // When "Prefer Music Only" is active, convert any remaining MV rows in the first
            // 20 tracks right away so the chart opens with official ATV tracks & 1:1 album covers,
            // then continue normalizing any deeper MV rows seamlessly in the background.
            var hasRemainingMV = false
            if preferMusicOnly && !ranked.isEmpty {
                let immediateCap = min(ranked.count, 20)
                let head = Array(ranked.prefix(immediateCap))
                let normalizedHead = await Self.resolveOfficialAudioTracks(head, repository: repository)
                guard !Task.isCancelled else { return self.tracksBySlot[chart.id] ?? ranked }
                ranked.replaceSubrange(0..<immediateCap, with: normalizedHead)
                hasRemainingMV = ranked.dropFirst(immediateCap).contains { $0.song.needsOfficialAudioLookup }
            }

            guard !Task.isCancelled else { return self.tracksBySlot[chart.id] ?? ranked }
            if !ranked.isEmpty {
                self.tracksBySlot[chart.id] = ranked
                self.tracksFetchedAt[chart.id] = now
                self.tracksPreferMusicOnly[chart.id] = preferMusicOnly
                self.persistTracksCache()

                if preferMusicOnly && hasRemainingMV {
                    let slot = chart.id
                    let snapshot = ranked
                    self.backgroundNormalizationTasks[slot]?.cancel()
                    self.backgroundNormalizationTasks[slot] = Task { @MainActor [weak self] in
                        let normalizedTail = await Self.resolveOfficialAudioTracks(
                            Array(snapshot.dropFirst(20)),
                            repository: repository
                        )
                        guard !Task.isCancelled, let self,
                              self.tracksPreferMusicOnly[slot] == true,
                              var current = self.tracksBySlot[slot],
                              current.count >= 20 + normalizedTail.count else { return }
                        current.replaceSubrange(20..<(20 + normalizedTail.count), with: normalizedTail)
                        self.tracksBySlot[slot] = current
                        self.persistTracksCache()
                        self.backgroundNormalizationTasks[slot] = nil
                    }
                }
            }
            return ranked
        }
        activeSlotTasks[chart.id] = task
        return await task.value
    }

    /// Resolves any MV rows (`song.needsOfficialAudioLookup`) in `tracks` to their official
    /// YouTube Music ATV audio tracks via the shared persistent ``AudioVersionMatchCache`` in
    /// low-concurrency batches (3 concurrent) to avoid rate-limiting and reuse prior matches.
    private nonisolated static func resolveOfficialAudioTracks(
        _ tracks: [InnerTubeParser.RankedChartTrack],
        repository: YTMusicRepository
    ) async -> [InnerTubeParser.RankedChartTrack] {
        let mvIndices = tracks.indices.filter { tracks[$0].song.needsOfficialAudioLookup }
        guard !mvIndices.isEmpty else { return tracks }

        var updated = tracks
        let batchSize = 3
        var cursor = 0
        while cursor < mvIndices.count {
            if Task.isCancelled { break }
            let slice = Array(mvIndices[cursor..<min(cursor + batchSize, mvIndices.count)])
            cursor += batchSize

            await withTaskGroup(of: (Int, Song?).self) { group in
                for idx in slice {
                    let original = tracks[idx].song
                    group.addTask(priority: .userInitiated) {
                        let resolved = await AudioVersionMatchCache.shared.resolve(original, repository: repository)
                        return (idx, resolved)
                    }
                }
                for await (idx, resolved) in group {
                    if let resolved, resolved.videoId != updated[idx].song.videoId, !resolved.isVideo {
                        updated[idx] = InnerTubeParser.RankedChartTrack(rank: updated[idx].rank, song: resolved)
                    }
                }
            }
        }
        return updated
    }

    // MARK: - Live fetching & regional fault tolerance

    private enum FetchPiece: Sendable {
        case region(String, InnerTubeParser.ChartPage?)
        case mandopop(browseId: String?, thumbnailUrl: String?, sourceTitle: String?, fallbackSongs: [Song])
        case globalRisingFallback(browseId: String?, thumbnailUrl: String?, sourceTitle: String?, fallbackSongs: [Song])
    }

    private nonisolated static func fetchAllCharts(
        repository: YTMusicRepository,
        preferMusicOnly: Bool
    ) async -> [ChartDescriptor] {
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
                    preferMusicOnly: preferMusicOnly,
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
                    preferMusicOnly: preferMusicOnly,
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
        if let tw = regionPages["TW"], let card = await buildDescriptorOrSongFallback(slot: .twWeekly, from: tw, preference: .weekly, preferMusicOnly: preferMusicOnly, repository: repository) {
            descriptors.append(card)
        }
        if let zz = regionPages["ZZ"], let card = await buildDescriptorOrSongFallback(slot: .globalWeekly, from: zz, preference: .weekly, preferMusicOnly: preferMusicOnly, repository: repository) {
            descriptors.append(card)
        }

        // 2. 每日與每週歌曲榜: 台灣 Top 50, 全球 Top 50, 華語熱門金曲
        if let tw = regionPages["TW"], let card = await buildDescriptorOrSongFallback(slot: .twTop50, from: tw, preference: .daily, preferMusicOnly: preferMusicOnly, repository: repository) {
            descriptors.append(card)
        }
        if let zz = regionPages["ZZ"], let card = await buildDescriptorOrSongFallback(slot: .globalTop50, from: zz, preference: .daily, preferMusicOnly: preferMusicOnly, repository: repository) {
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
        if let jp = regionPages["JP"], let card = await buildDescriptorOrSongFallback(slot: .japanChart, from: jp, preference: .weekly, preferMusicOnly: preferMusicOnly, repository: repository) {
            descriptors.append(card)
        }
        if let kr = regionPages["KR"], let card = await buildDescriptorOrSongFallback(slot: .koreaChart, from: kr, preference: .weekly, preferMusicOnly: preferMusicOnly, repository: repository) {
            descriptors.append(card)
        }
        if let zz = regionPages["ZZ"], let trendingCard = buildDescriptor(slot: .globalRising, from: zz, preference: .trendingStrict, preferMusicOnly: preferMusicOnly) {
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
        } else if let tw = regionPages["TW"], let trendingCard = buildDescriptor(slot: .globalRising, from: tw, preference: .trendingStrict, preferMusicOnly: preferMusicOnly) {
            descriptors.append(trendingCard)
        }

        return descriptors
    }

    private enum PlaylistPreference {
        case weekly
        case daily
        case trendingStrict
    }

    private nonisolated static func buildDescriptorOrSongFallback(
        slot: ChartSlotID,
        from page: InnerTubeParser.ChartPage,
        preference: PlaylistPreference,
        preferMusicOnly: Bool,
        repository: YTMusicRepository
    ) async -> ChartDescriptor? {
        if let built = buildDescriptor(slot: slot, from: page, preference: preference, preferMusicOnly: preferMusicOnly) {
            return built
        }
        guard preferMusicOnly else { return nil }
        // Region page only exposed `TOP 100 VIDEOS` with no pure song chart: search a clean
        // official Top Songs playlist instead of falling back to MV charts.
        let queries: [String]
        switch slot {
        case .twWeekly, .twTop50:
            queries = ["Top 100 Songs Taiwan", "台灣熱門歌曲 Top 50", "Taiwan Top Songs"]
        case .globalWeekly, .globalTop50:
            queries = ["Top 100 Songs Global", "Global Top 50 Songs", "Top Songs Global"]
        case .japanChart:
            queries = ["Top 100 Songs Japan", "Japan Top 50 Songs", "日本熱門歌曲排行"]
        case .koreaChart:
            queries = ["Top 100 Songs South Korea", "Korea Top 50 Songs", "韓國熱門歌曲排行"]
        case .mandopopHits:
            queries = ["華語熱門金曲", "Mandopop Top Hits"]
        case .globalRising:
            queries = ["Global Trending Songs", "Top Trending Songs"]
        }
        let found = await searchChartPlaylist(queries: queries, preferMusicOnly: true, repository: repository)
        if found.browseId != nil || !found.fallbackSongs.isEmpty {
            let seeds = found.fallbackSongs.prefix(slot.trackLimit).enumerated().map {
                InnerTubeParser.RankedChartTrack(rank: $0 + 1, song: $1)
            }
            return ChartDescriptor(
                id: slot,
                browseId: found.browseId,
                thumbnailUrl: found.thumbnailUrl ?? seeds.first?.song.thumbnailUrl,
                sourceTitle: found.title,
                seedTracks: seeds
            )
        }
        // Final fallback if pure song playlist search returned nothing (still converted track-by-track in loadTracks).
        return buildDescriptor(slot: slot, from: page, preference: preference, preferMusicOnly: false)
    }

    private nonisolated static func buildDescriptor(
        slot: ChartSlotID,
        from page: InnerTubeParser.ChartPage,
        preference: PlaylistPreference,
        preferMusicOnly: Bool
    ) -> ChartDescriptor? {
        func isLive(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            let low = entry.title.lowercased()
            return low.contains("live performance") || low.contains("現場表演") || low.contains("ライブ")
        }
        func isVideoChart(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            let combined = (entry.title + " " + entry.sectionTitle).lowercased()
            return combined.contains("music video")
                || combined.contains("top 100 videos")
                || combined.contains("video chart")
                || combined.contains("top videos")
                || combined.contains("videos")
                || combined.contains("影片")
                || combined.contains("音樂錄影帶")
                || combined.contains("ビデオ")
                || combined.contains("뮤직비디오")
        }
        func isSongChart(_ entry: InnerTubeParser.ChartPlaylistEntry) -> Bool {
            guard !isVideoChart(entry) else { return false }
            let combined = (entry.title + " " + entry.sectionTitle).lowercased()
            return combined.contains("top songs")
                || combined.contains("top 100 songs")
                || combined.contains("daily top songs")
                || combined.contains("熱門歌曲")
                || combined.contains("熱門單曲")
                || combined.contains("歌曲榜")
                || combined.contains("歌曲排行")
                || combined.contains("ソング")
                || combined.contains("인기곡")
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

        if preferMusicOnly {
            let songOnlyPool = pool.filter { !isVideoChart($0) }
            let pureTopSongs = page.topSongs.filter { !$0.song.isVideo }
            let pureTrendingSongs = page.trendingSongs.filter { !$0.song.isVideo }

            switch preference {
            case .weekly:
                // 1) Explicit pure Top Songs playlist card (never TOP 100 VIDEOS)
                if let songCard = songOnlyPool.first(where: { isSongChart($0) && !isDaily($0) && !isTrending($0) })
                    ?? songOnlyPool.first(where: { !isDaily($0) && !isTrending($0) }) {
                    return ChartDescriptor(
                        id: slot,
                        browseId: songCard.browseId,
                        thumbnailUrl: songCard.thumbnailUrl ?? pureTopSongs.first?.song.thumbnailUrl,
                        sourceTitle: songCard.title,
                        seedTracks: Array((pureTopSongs.isEmpty ? page.topSongs : pureTopSongs).prefix(slot.trackLimit))
                    )
                }
                // 2) Direct Top Songs shelf (`topSongsBrowseId` / `topSongs`) from `FEmusic_charts`
                if page.topSongsBrowseId != nil || !pureTopSongs.isEmpty {
                    let seeds = pureTopSongs.isEmpty ? page.topSongs : pureTopSongs
                    return ChartDescriptor(
                        id: slot,
                        browseId: page.topSongsBrowseId,
                        thumbnailUrl: seeds.first?.song.thumbnailUrl,
                        sourceTitle: "Top Songs",
                        seedTracks: Array(seeds.prefix(slot.trackLimit))
                    )
                }
                return nil

            case .daily:
                if let dailySongCard = songOnlyPool.first(where: { isSongChart($0) && isDaily($0) })
                    ?? songOnlyPool.first(where: isDaily)
                    ?? songOnlyPool.first(where: { isSongChart($0) && !isTrending($0) }) {
                    return ChartDescriptor(
                        id: slot,
                        browseId: dailySongCard.browseId,
                        thumbnailUrl: dailySongCard.thumbnailUrl ?? pureTopSongs.first?.song.thumbnailUrl,
                        sourceTitle: dailySongCard.title,
                        seedTracks: Array((pureTopSongs.isEmpty ? page.topSongs : pureTopSongs).prefix(slot.trackLimit))
                    )
                }
                if page.topSongsBrowseId != nil || !pureTopSongs.isEmpty {
                    let seeds = pureTopSongs.isEmpty ? page.topSongs : pureTopSongs
                    return ChartDescriptor(
                        id: slot,
                        browseId: page.topSongsBrowseId,
                        thumbnailUrl: seeds.first?.song.thumbnailUrl,
                        sourceTitle: "Top Songs",
                        seedTracks: Array(seeds.prefix(slot.trackLimit))
                    )
                }
                return nil

            case .trendingStrict:
                if let trendSongCard = songOnlyPool.first(where: isTrending) {
                    return ChartDescriptor(
                        id: slot,
                        browseId: trendSongCard.browseId,
                        thumbnailUrl: trendSongCard.thumbnailUrl ?? pureTrendingSongs.first?.song.thumbnailUrl,
                        sourceTitle: trendSongCard.title,
                        seedTracks: Array((pureTrendingSongs.isEmpty ? page.trendingSongs : pureTrendingSongs).prefix(slot.trackLimit))
                    )
                }
                if page.trendingBrowseId != nil || !pureTrendingSongs.isEmpty {
                    let seeds = pureTrendingSongs.isEmpty ? page.trendingSongs : pureTrendingSongs
                    return ChartDescriptor(
                        id: slot,
                        browseId: page.trendingBrowseId,
                        thumbnailUrl: seeds.first?.song.thumbnailUrl,
                        sourceTitle: "Trending Songs",
                        seedTracks: Array(seeds.prefix(slot.trackLimit))
                    )
                }
                return nil
            }
        }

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
        preferMusicOnly: Bool,
        repository: YTMusicRepository
    ) async -> (browseId: String?, thumbnailUrl: String?, title: String?, fallbackSongs: [Song]) {
        func looksLikeVideoPlaylist(_ title: String) -> Bool {
            let low = title.lowercased()
            return low.contains("music video")
                || low.contains("top 100 videos")
                || low.contains("videos")
                || low.contains(" mv")
                || low.contains("[mv]")
                || low.contains("(mv)")
                || low.contains("影片")
                || low.contains("音樂錄影帶")
        }

        for query in queries {
            if let results = try? await repository.search(query: query, filter: .playlists) {
                for row in results {
                    if case .browse(let item) = row,
                       item.type == .playlist || item.browseId.hasPrefix("VL") {
                        if preferMusicOnly && looksLikeVideoPlaylist(item.title) { continue }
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

    private nonisolated static var hubCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("bitchord_charts_hub_v2.json")
    }

    private nonisolated static var tracksCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("bitchord_chart_tracks_v2.json")
    }

    private func restoreCachesOffMain() async {
        let hubURL = Self.hubCacheURL
        let tracksURL = Self.tracksCacheURL
        let (hubPayload, tracksDict) = await Task.detached(priority: .userInitiated) { () -> (HubCachePayload?, [String: TracksCacheEntry]?) in
            let hub: HubCachePayload? = {
                guard let url = hubURL,
                      let data = try? Data(contentsOf: url),
                      let payload = try? JSONDecoder().decode(HubCachePayload.self, from: data),
                      !payload.charts.isEmpty else { return nil }
                return payload
            }()
            let tracks: [String: TracksCacheEntry]? = {
                guard let url = tracksURL,
                      let data = try? Data(contentsOf: url),
                      let decoded = try? JSONDecoder().decode([String: TracksCacheEntry].self, from: data) else { return nil }
                return decoded
            }()
            return (hub, tracks)
        }.value

        if charts.isEmpty, let payload = hubPayload {
            charts = payload.charts
            lastUpdated = payload.fetchedAt
            cachedLanguageTag = payload.languageTag
            cachedPreferMusicOnly = payload.preferMusicOnly
        }
        if let decoded = tracksDict {
            for (key, entry) in decoded {
                guard let slot = ChartSlotID(rawValue: key), !entry.tracks.isEmpty, tracksBySlot[slot] == nil else { continue }
                tracksBySlot[slot] = entry.tracks
                tracksFetchedAt[slot] = entry.fetchedAt
                tracksPreferMusicOnly[slot] = entry.preferMusicOnly
            }
        }
    }

    private func persistHubCache(_ payload: HubCachePayload) {
        guard let url = Self.hubCacheURL else { return }
        Self.diskQueue.async {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func persistTracksCache() {
        guard let url = Self.tracksCacheURL else { return }
        var dict: [String: TracksCacheEntry] = [:]
        for (slot, tracks) in tracksBySlot where !tracks.isEmpty {
            dict[slot.rawValue] = TracksCacheEntry(
                fetchedAt: tracksFetchedAt[slot] ?? Date(),
                preferMusicOnly: tracksPreferMusicOnly[slot] ?? AppSettings.shared.preferMusicOnly,
                tracks: tracks
            )
        }
        let snapshot = dict
        Self.diskQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
