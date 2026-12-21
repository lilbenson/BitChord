import BitChordCore
import Foundation
import InnerTube
import Observation
import SwiftUI

/// Festival & seasonal themes dynamically selected by combining the device's Gregorian and
/// Chinese (lunar) calendars. Eight festival windows take priority; all other dates fall back
/// cleanly to Spring / Summer / Autumn / Winter.
enum SeasonalTheme: String, Codable, CaseIterable, Hashable, Sendable {
    // 8 priority festival windows
    case springFestival
    case valentinesDay
    case graduationSeason
    case qixiFestival
    case midAutumnFestival
    case halloween
    case christmas
    case newYearEve

    // 4 seasonal fallbacks
    case spring
    case summer
    case autumn
    case winter

    var isFestival: Bool {
        switch self {
        case .springFestival, .valentinesDay, .graduationSeason, .qixiFestival,
             .midAutumnFestival, .halloween, .christmas, .newYearEve:
            return true
        case .spring, .summer, .autumn, .winter:
            return false
        }
    }

    var localizedTitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival: return zh ? "新春賀歲精選" : "Lunar New Year Picks"
        case .valentinesDay: return zh ? "情人節浪漫特輯" : "Valentine's Romance"
        case .graduationSeason: return zh ? "畢業季青春回憶" : "Graduation Memories"
        case .qixiFestival: return zh ? "七夕情歌精選" : "Qixi Love Songs"
        case .midAutumnFestival: return zh ? "中秋月夜好時光" : "Mid-Autumn Moonlight"
        case .halloween: return zh ? "萬聖節暗夜派對" : "Halloween Night Party"
        case .christmas: return zh ? "聖誕冬日氛圍" : "Christmas Warmth"
        case .newYearEve: return zh ? "跨年倒數派對" : "New Year's Eve Party"
        case .spring: return zh ? "春日輕快旋律" : "Spring Breeze Picks"
        case .summer: return zh ? "盛夏清涼歌單" : "Summer Vibes"
        case .autumn: return zh ? "秋日微風抒情" : "Autumn Acoustic & Chill"
        case .winter: return zh ? "冬日暖心精選" : "Cozy Winter Warmth"
        }
    }

    var localizedSubtitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival: return zh ? "農曆新年必聽・喜氣團圓應景歌單" : "Festive favourites for the Lunar New Year"
        case .valentinesDay: return zh ? "甜蜜告白與微醺情歌・陪伴約會時光" : "Sweet love songs for date night"
        case .graduationSeason: return zh ? "鳳凰花開・獻給青春與啟程的歌" : "Anthems for friendship and new beginnings"
        case .qixiFestival: return zh ? "農曆七夕浪漫星夜・心動華語與西洋情歌" : "Romantic tracks under the Qixi starlight"
        case .midAutumnFestival: return zh ? "花好月圓・賞月烤肉與夜色抒情精選" : "Moonlit ballads & cosy autumn gatherings"
        case .halloween: return zh ? "神秘暗黑節奏與狂歡派對歌單" : "Spooky grooves & midnight party hits"
        case .christmas: return zh ? "平安夜與聖誕節必備・溫馨經典與冬日爵士" : "Holiday classics & cosy winter jazz"
        case .newYearEve: return zh ? "迎接新年・高能量派對與年度回顧金曲" : "High-energy countdown & year-end hits"
        case .spring: return zh ? "換季應景歌單・清新民謠與舒心流行" : "Fresh indie & upbeat melodies for spring"
        case .summer: return zh ? "仲夏應景歌單・海風律動與清爽節奏" : "Sun-soaked beats & breezy summer anthems"
        case .autumn: return zh ? "入秋應景歌單・溫柔木吉他與城市夜色" : "Warm acoustic & late-night autumn chill"
        case .winter: return zh ? "嚴冬應景歌單・療癒鋼琴與暖心抒情" : "Warm ballads & comforting winter sounds"
        }
    }

    var badgeText: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival: return zh ? "農曆春節" : "LUNAR NEW YEAR"
        case .valentinesDay: return zh ? "情人節限定" : "VALENTINE'S"
        case .graduationSeason: return zh ? "畢業季特輯" : "GRADUATION"
        case .qixiFestival: return zh ? "農曆七夕" : "QIXI"
        case .midAutumnFestival: return zh ? "農曆中秋" : "MID-AUTUMN"
        case .halloween: return zh ? "萬聖節限定" : "HALLOWEEN"
        case .christmas: return zh ? "聖誕限定" : "CHRISTMAS"
        case .newYearEve: return zh ? "跨年限定" : "NEW YEAR"
        case .spring: return zh ? "春季精選" : "SPRING"
        case .summer: return zh ? "夏季精選" : "SUMMER"
        case .autumn: return zh ? "秋季精選" : "AUTUMN"
        case .winter: return zh ? "冬季精選" : "WINTER"
        }
    }

    var symbolName: String {
        switch self {
        case .springFestival: return "sparkles"
        case .valentinesDay: return "heart.fill"
        case .graduationSeason: return "graduationcap.fill"
        case .qixiFestival: return "moon.stars.fill"
        case .midAutumnFestival: return "moon.fill"
        case .halloween: return "theatermasks.fill"
        case .christmas: return "snowflake"
        case .newYearEve: return "party.popper.fill"
        case .spring: return "leaf.fill"
        case .summer: return "sun.max.fill"
        case .autumn: return "wind"
        case .winter: return "cloud.snow.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .springFestival: return Color(red: 0.96, green: 0.28, blue: 0.26)
        case .valentinesDay: return Color(red: 0.98, green: 0.30, blue: 0.52)
        case .graduationSeason: return Color(red: 0.36, green: 0.68, blue: 0.98)
        case .qixiFestival: return Color(red: 0.72, green: 0.48, blue: 0.98)
        case .midAutumnFestival: return Color(red: 0.98, green: 0.74, blue: 0.28)
        case .halloween: return Color(red: 0.98, green: 0.48, blue: 0.16)
        case .christmas: return Color(red: 0.94, green: 0.26, blue: 0.32)
        case .newYearEve: return Color(red: 0.98, green: 0.78, blue: 0.24)
        case .spring: return Color(red: 0.96, green: 0.54, blue: 0.68)
        case .summer: return Color(red: 0.20, green: 0.78, blue: 0.88)
        case .autumn: return Color(red: 0.92, green: 0.54, blue: 0.26)
        case .winter: return Color(red: 0.52, green: 0.74, blue: 0.98)
        }
    }

    /// Primary & fallback YouTube Music playlist search queries for each festival / season.
    var searchQueries: [String] {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival:
            return zh
                ? ["新年快樂 賀歲歌曲 歌單", "春節 過年 必聽 華語流行"]
                : ["Chinese New Year songs playlist", "Lunar New Year festive music"]
        case .valentinesDay:
            return zh
                ? ["情人節 浪漫情歌 歌單", "Valentine's Day romantic love songs"]
                : ["Valentine's Day love songs playlist", "Romantic date night hits"]
        case .graduationSeason:
            return zh
                ? ["畢業歌 青春回憶 華語 歌單", "畢業季 必聽 經典歌曲"]
                : ["Graduation songs playlist", "Nostalgic youth anthems"]
        case .qixiFestival:
            return zh
                ? ["七夕 浪漫華語情歌 歌單", "七夕情人節 心動情歌精選"]
                : ["Romantic Chinese love songs", "Starry night love ballads"]
        case .midAutumnFestival:
            return zh
                ? ["中秋節 賞月 抒情歌單", "中秋烤肉 華語經典派對"]
                : ["Mid-Autumn Festival moonlight songs", "Autumn night chill acoustic"]
        case .halloween:
            return zh
                ? ["萬聖節 派對 音樂 歌單", "Halloween party hits playlist"]
                : ["Halloween party hits playlist", "Spooky dark pop vibes"]
        case .christmas:
            return zh
                ? ["聖誕節 必聽經典 歌單", "Christmas hits cozy winter jazz"]
                : ["Christmas classics hits playlist", "Cozy Christmas winter jazz"]
        case .newYearEve:
            return zh
                ? ["跨年派對 嗨歌 必聽 歌單", "New Year's Eve party countdown hits"]
                : ["New Year's Eve party hits playlist", "Countdown dance party anthems"]
        case .spring:
            return zh
                ? ["春天 輕快 華語流行 歌單", "Spring chill acoustic pop"]
                : ["Spring vibes chill pop playlist", "Fresh acoustic morning"]
        case .summer:
            return zh
                ? ["夏日 清涼 海邊 華語歌單", "Summer hits beach vibes"]
                : ["Summer hits beach vibes playlist", "Upbeat summer pop"]
        case .autumn:
            return zh
                ? ["秋天 微風 抒情 華語歌單", "Autumn chill acoustic ballads"]
                : ["Autumn chill acoustic playlist", "Cozy fall indie folk"]
        case .winter:
            return zh
                ? ["冬天 暖心 抒情 華語歌單", "Winter cozy chill ballads"]
                : ["Cozy winter ballads playlist", "Warm winter acoustic chill"]
        }
    }
}

/// Resolves the active ``SeasonalTheme`` for any date using both Gregorian and Chinese calendars.
enum SeasonalDateResolver {
    static func resolve(for date: Date = Date(), timeZone: TimeZone = .current) -> SeasonalTheme {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let g = gregorian.dateComponents([.month, .day], from: date)
        let gMonth = g.month ?? 1
        let gDay = g.day ?? 1

        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = timeZone
        let c = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        let cMonth = c.month ?? 1
        let cDay = c.day ?? 1
        let cLeap = c.isLeapMonth ?? false

        // Peak precedence: if Valentine's peak (Feb 13-14) overlaps late CNY (Lunar 1/7-1/15),
        // honour Valentine's Day; during CNY core days (12/28-1/6), Spring Festival leads.
        let isSpringFestivalCore = !cLeap && ((cMonth == 12 && cDay >= 28) || (cMonth == 1 && cDay <= 6))
        let isSpringFestivalWindow = !cLeap && ((cMonth == 12 && cDay >= 23) || (cMonth == 1 && cDay <= 15))
        let isValentinePeak = gMonth == 2 && (13...14).contains(gDay)
        let isValentineWindow = gMonth == 2 && (8...15).contains(gDay)

        if isSpringFestivalCore { return .springFestival }
        if isValentinePeak { return .valentinesDay }
        if isSpringFestivalWindow { return .springFestival }
        if isValentineWindow { return .valentinesDay }

        // Lunar Qixi (7/1 - 7/8) & Mid-Autumn (8/8 - 8/17)
        if !cLeap && cMonth == 7 && (1...8).contains(cDay) { return .qixiFestival }
        if !cLeap && cMonth == 8 && (8...17).contains(cDay) { return .midAutumnFestival }

        // Gregorian Graduation (5/20 - 6/30), Halloween (10/22 - 11/1), Christmas (12/10 - 12/26), New Year (12/27 - 1/3)
        if (gMonth == 5 && gDay >= 20) || (gMonth == 6 && gDay <= 30) { return .graduationSeason }
        if (gMonth == 10 && gDay >= 22) || (gMonth == 11 && gDay == 1) { return .halloween }
        if gMonth == 12 && (10...26).contains(gDay) { return .christmas }
        if (gMonth == 12 && gDay >= 27) || (gMonth == 1 && gDay <= 3) { return .newYearEve }

        // Seasonal fallback (Gregorian meteorological seasons)
        switch gMonth {
        case 3...5: return .spring
        case 6...8: return .summer
        case 9...11: return .autumn
        default: return .winter
        }
    }

    static func dayKey(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
    }
}

/// Persisted daily cache + fetcher for the Home "節慶與季節應景歌單" section.
/// Updates at most once per calendar day (or on explicit pull-to-refresh) so switching tabs back to
/// Home never triggers redundant YouTube Music searches.
@MainActor
@Observable
final class SeasonalPlaylistStore {
    static let shared = SeasonalPlaylistStore()

    private struct CachePayload: Codable {
        let dayKey: String
        let theme: SeasonalTheme
        let languageTag: String
        let preferMusicOnly: Bool
        let items: [ShelfItem]
        let fetchedAt: Date
    }

    private(set) var theme: SeasonalTheme = SeasonalDateResolver.resolve()
    private(set) var items: [ShelfItem] = []
    private(set) var isLoading = false

    @ObservationIgnored private var cachedDayKey: String?
    @ObservationIgnored private var cachedLanguageTag: String?
    @ObservationIgnored private var cachedPreferMusicOnly: Bool?
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    private init() {
        restoreFromDisk()
    }

    func loadIfNeeded(
        repository: YTMusicRepository,
        preferMusicOnly: Bool? = nil,
        force: Bool = false
    ) async {
        let preferMusicOnly = preferMusicOnly ?? AppSettings.shared.preferMusicOnly
        let now = Date()
        let currentTheme = SeasonalDateResolver.resolve(for: now)
        let todayKey = SeasonalDateResolver.dayKey(for: now)
        let langTag = LanguageBundle.isTraditionalChinese ? "zh-TW" : LanguageBundle.locale.identifier

        if theme != currentTheme {
            theme = currentTheme
        }

        // Hit fresh daily cache in memory (or restore from disk first).
        if !force {
            if cachedDayKey == todayKey, cachedLanguageTag == langTag, cachedPreferMusicOnly == preferMusicOnly, !items.isEmpty {
                return
            }
            if items.isEmpty {
                restoreFromDisk()
                if cachedDayKey == todayKey, cachedLanguageTag == langTag, cachedPreferMusicOnly == preferMusicOnly, theme == currentTheme, !items.isEmpty {
                    return
                }
            }
        }

        if let existing = activeTask {
            await existing.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoading = self.items.isEmpty
            defer {
                self.isLoading = false
                self.activeTask = nil
            }
            let queries = currentTheme.searchQueries
            let fetched = await Self.fetchItems(queries: queries, preferMusicOnly: preferMusicOnly, repository: repository)
            guard !Task.isCancelled else { return }
            if !fetched.isEmpty {
                self.theme = currentTheme
                self.items = fetched
                self.cachedDayKey = todayKey
                self.cachedLanguageTag = langTag
                self.cachedPreferMusicOnly = preferMusicOnly
                self.persistToDisk(CachePayload(
                    dayKey: todayKey,
                    theme: currentTheme,
                    languageTag: langTag,
                    preferMusicOnly: preferMusicOnly,
                    items: fetched,
                    fetchedAt: now
                ))
            } else if self.cachedDayKey != todayKey, self.theme != currentTheme {
                // Theme rolled over and network failed: avoid showing stale content from a different festival.
                self.items = []
            }
        }
        activeTask = task
        await task.value
    }

    private nonisolated static func fetchItems(
        queries: [String],
        preferMusicOnly: Bool,
        repository: YTMusicRepository
    ) async -> [ShelfItem] {
        var collected: [ShelfItem] = []
        var seen: Set<String> = []

        func looksLikeVideoPlaylist(_ title: String) -> Bool {
            let low = title.lowercased()
            return low.contains("music video")
                || low.contains(" mv")
                || low.contains("[mv]")
                || low.contains("(mv)")
                || low.contains("影片")
                || low.contains("音樂錄影帶")
        }

        func append(_ item: ShelfItem) {
            guard item.browseId != nil || item.videoId != nil else { return }
            let key = item.browseId.map { "b:\($0)" } ?? item.videoId.map { "v:\($0)" } ?? item.title.lowercased()
            if seen.insert(key).inserted {
                collected.append(item)
            }
        }

        // 1. Search playlists first (matches Apple Music curated playlist cards).
        for query in queries {
            guard collected.count < 12 else { break }
            if let results = try? await repository.search(query: query, filter: .playlists) {
                for row in results {
                    if case .browse(let browse) = row, browse.type == .playlist || browse.browseId.hasPrefix("VL") {
                        if preferMusicOnly && looksLikeVideoPlaylist(browse.title) { continue }
                        append(ShelfItem(
                            title: browse.title,
                            subtitle: browse.subtitle,
                            thumbnailUrl: browse.thumbnailUrl,
                            videoId: nil,
                            browseId: browse.browseId
                        ))
                        if collected.count >= 12 { break }
                    }
                }
            }
        }

        // 2. Fallback to songs/mixed results if playlist search returned too few items.
        if collected.count < 4, let primaryQuery = queries.first {
            if let mixed = try? await repository.search(query: primaryQuery, filter: .all) {
                for row in mixed {
                    switch row {
                    case .browse(let browse) where browse.type == .playlist || browse.type == .album:
                        append(ShelfItem(
                            title: browse.title,
                            subtitle: browse.subtitle,
                            thumbnailUrl: browse.thumbnailUrl,
                            videoId: nil,
                            browseId: browse.browseId
                        ))
                    case .topTrack(let song), .track(let song) where !song.isVideo:
                        append(ShelfItem(
                            title: song.title,
                            subtitle: song.artist,
                            thumbnailUrl: song.thumbnailUrl,
                            videoId: song.videoId,
                            browseId: nil
                        ))
                    default:
                        break
                    }
                    if collected.count >= 12 { break }
                }
            }
        }

        return Array(collected.prefix(12))
    }

    // MARK: - Disk cache

    private static var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("bitchord_seasonal_playlists_v2.json")
    }

    private func restoreFromDisk() {
        guard let url = Self.cacheFileURL,
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(CachePayload.self, from: data) else {
            return
        }
        let currentTheme = SeasonalDateResolver.resolve()
        let currentLang = LanguageBundle.isTraditionalChinese ? "zh-TW" : LanguageBundle.locale.identifier
        guard payload.theme == currentTheme, payload.languageTag == currentLang, !payload.items.isEmpty else {
            return
        }
        theme = payload.theme
        items = payload.items
        cachedDayKey = payload.dayKey
        cachedLanguageTag = payload.languageTag
        cachedPreferMusicOnly = payload.preferMusicOnly
    }

    private func persistToDisk(_ payload: CachePayload) {
        guard let url = Self.cacheFileURL,
              let data = try? JSONEncoder().encode(payload) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }
}

/// OLED-friendly dark Apple Music–styled seasonal & festival shelf rendered directly below
/// Home's "專輯和單曲" section.
struct SeasonalPlaylistShelfView: View {
    let theme: SeasonalTheme
    let items: [ShelfItem]
    let isLoading: Bool
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if !items.isEmpty || isLoading {
            VStack(alignment: .leading, spacing: 0) {
                header
                if items.isEmpty && isLoading {
                    ShelfCardsSkeleton()
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        let entries = stableEntries(from: items)
                        LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                            ForEach(entries) { entry in
                                HomeShelfCard(item: entry.item)
                                    .cardGestures(item: entry.item, onOpen: onOpen, onMenu: onMenu)
                                    .prefetchingCovers(after: entry.index, in: items, ahead: 6, pixels: ArtworkSize.card) { [$0.thumbnailUrl] }
                            }
                        }
                        .padding(.horizontal, BrowseMetrics.gutter)
                    }
                    .scrollClipDisabled()
                }
            }
            .padding(.bottom, BrowseMetrics.shelfBottom)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.seasonalShelf")
        }
    }

    private struct CardEntry: Identifiable {
        let id: String
        let index: Int
        let item: ShelfItem
    }

    private func stableEntries(from items: [ShelfItem]) -> [CardEntry] {
        var counts: [String: Int] = [:]
        return items.enumerated().map { index, item in
            let base = item.browseId ?? item.videoId ?? "\(item.title)|\(item.subtitle)"
            let occ = counts[base, default: 0]
            counts[base] = occ + 1
            return CardEntry(id: occ == 0 ? base : "\(base)#\(occ)", index: index, item: item)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: theme.symbolName)
                        .font(.system(size: 10, weight: .bold))
                    Text(theme.badgeText)
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(theme.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.accentColor.opacity(0.28), lineWidth: 0.5)
                )
            }

            Text(theme.localizedTitle)
                .font(BrowseFont.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)

            Text(theme.localizedSubtitle)
                .font(BrowseFont.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }
}
