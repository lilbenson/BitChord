import BitChordCore
import Foundation

/// Optional track identity passed to ``LyricsTranslator`` so Tier 2 can look up human-curated
/// bilingual translations (`tlyric`) on NetEase Cloud Music before falling back to machine
/// translation.
public struct LyricsTranslationTrackMetadata: Hashable, Sendable {
    public var title: String
    public var artist: String
    public var durationMs: Int

    public init(title: String, artist: String, durationMs: Int = 0) {
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
    }
}

/// Which tier produced a lyric translation, recorded in cache and debug logs.
public enum LyricsTranslationSource: String, Codable, Hashable, Sendable {
    case cache
    case llmAI
    case neteaseHuman
    case machineFallback
    case embedded

    public var logLabel: String {
        switch self {
        case .cache: return "快取"
        case .llmAI: return "AI 語境意譯"
        case .neteaseHuman: return "網易雲人工翻譯"
        case .machineFallback: return "機翻備援"
        case .embedded: return "內嵌雙語"
        }
    }
}

/// Aggressive title & primary-artist cleaner dedicated to human-translation lookup:
/// strips Live / Tour / Concert / Remix / Remastered / feat. / MV / version suffixes so
/// concert recordings and long YouTube titles still match the studio track's NetEase `tlyric`.
enum LyricsTranslationTitleCleaner {
    private static let whitespace = LyricsRegex(#"[\s\u3000\p{Zs}]+"#, fallback: "[ \t\n\r]+")

    /// Bracketed performance, remix, remaster, or version qualifiers (half-width & full-width).
    private static let bracketedEditions = LyricsRegex(
        #"[ \t\u3000]*[(\[（【][^)\]）】]*(?:\b(?:live|concert|tour|acoustic|unplugged|sessions?|encore|stage|performance|fancam|remix|mix|edit|extended|club|vip|sped\s*up|slowed|reverb|nightcore|instrumental|karaoke|demo|re-?record(?:ed)?|remaster(?:ed)?|deluxe|bonus|anniversary|explicit|clean|single|album|taylor'?s\s+version|from\s+the\s+vault|ver\.?|version|radio|mtv|bbc|npr|tiny\s+desk|colors|vevo)\b|現場|现场|巡演|演唱會|演唱会|不插電|不插电|重製|重制|混音|純享|纯享|獨享|独享|完整|精選|精选|紀念|纪念|版)[^)\]）】]*[)\]）】]"#,
        caseInsensitive: true,
        fallback: #"\s*[\(\[][^\)\]]*(?:live|tour|remix|remaster|feat|ft|version|acoustic)[^\)\]]*[\)\]]"#
    )

    /// Unbracketed trailing qualifiers after a separator (` - Live at ...`, ` - 2023 Remaster`,
    /// ` | Tour`, ` 現場版`, etc.).
    private static let trailingEditions = LyricsRegex(
        #"(?:[ \t\u3000]*[-–—|/][ \t\u3000]*(?:(?:\d{4}[ \t\u3000]*)?(?:\b(?:live|concert|tour|acoustic|unplugged|sessions?|remix|mix|edit|extended|remaster(?:ed)?|deluxe|bonus|version|ver\.?|from\s+the|at\s+the|taylor'?s\s+version|sped\s*up|slowed)\b|現場|现场|巡演|演唱會|演唱会|不插電|不插电|混音|重製|重制)).*$)"#,
        caseInsensitive: true,
        fallback: #"\s*[-|/]\s*(?:live|tour|remix|remaster|acoustic|version).*$"#
    )

    /// Bare trailing live/tour phrases without dash separators (e.g. `"Song Live at Wembley"`,
    /// `"歌名 現場版"`).
    private static let bareTrailingLive = LyricsRegex(
        #"[ \t\u3000]+(?:\blive\s+(?:at|from|in|on)\b.*$|\blive\b[ \t\u3000]*$|(?:現場版?|现场版?|巡演現場|巡演现场|演唱會現場|演唱会现场)[ \t\u3000]*$)"#,
        caseInsensitive: true,
        fallback: #"\s+live\s+(?:at|from|in|on)\s+.*$"#
    )

    /// Splits multi-artist credits to isolate the primary vocalist for search queries.
    private static let primaryArtistSplit = LyricsRegex(
        #"\s*(?:[,&/;·|、，／＆・]|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|\band\b|\bx\b|×)\s*"#,
        caseInsensitive: true,
        fallback: #"\s*[,&/;]\s*"#
    )

    static func cleanTitle(_ raw: String) -> String {
        var working = raw.forLyricsSearch
        working = bracketedEditions.replacing(in: working, with: " ")
        working = trailingEditions.replacing(in: working, with: " ")
        working = bareTrailingLive.replacing(in: working, with: " ")
        let cleaned = whitespace.replacing(in: working, with: " ")
            .kTrimmed
            .kTrimmingEnd([",", "-", "–", "—", "|", "/"])
            .kTrimmed
        return cleaned.kIsBlank ? raw.forLyricsSearch : cleaned
    }

    static func cleanPrimaryArtist(_ raw: String) -> String {
        var value = raw.artistForLyricsSearch
        if value.lowercased().hasSuffix("vevo"), value.count > 4 {
            let trimmed = String(value.dropLast(4)).kTrimmed
            if !trimmed.isEmpty { value = trimmed }
        }
        let parts = primaryArtistSplit.split(value).map(\.kTrimmed).filter { !$0.kIsBlank }
        return parts.first ?? value
    }

    static func wasEditionStripped(raw: String, cleaned: String) -> Bool {
        LyricsValidation.normalizedCore(raw) != LyricsValidation.normalizedCore(cleaned)
    }
}

/// Fetches human-translated lyrics (`tlyric`) from NetEase Cloud Music within a strict ~2 s budget,
/// aligns them to the currently loaded lyric lines by offset-compensated timestamps + normalized
/// text matching, and converts Simplified Chinese to Traditional Chinese (`Hans-Hant`).
struct NetEaseTranslationFetcher: Sendable {
    struct FetchResult: Sendable {
        let songId: Int
        let songName: String
        /// Aligned 1-to-1 with `slots` (`nil` where NetEase had no translation for that slot).
        let slotTranslations: [String?]
        let matchedCount: Int
        let totalCount: Int
    }

    struct TimedEntry: Sendable {
        let timeMs: Int
        let text: String
    }

    private static let searchURL = "https://music.163.com/api/search/get/web"
    private static let lyricURL = "https://interface3.music.163.com/api/song/lyric"
    private static let headers: [String: String] = [
        "Referer": "https://music.163.com/",
        "Origin": "https://music.163.com",
        "User-Agent": BitChordHTTP.UserAgent.chromeDesktop,
    ]
    /// Strict budget so slow / blocked NetEase responses fall back smoothly to machine translation.
    private static let totalDeadline: TimeInterval = 2.2
    private static let requestDeadline: TimeInterval = 2.0

    /// Matches every `[mm:ss.xx]` or `[mm:ss.xxx]` timestamp on an LRC line (including multi-tag lines).
    private static let lrcStamp = LyricsRegex(
        #"\[([0-9]{1,3}):([0-9]{2})[.:]([0-9]{2,3})\]"#,
        fallback: #"\[([0-9]{1,2}):([0-9]{2})\.([0-9]{2,3})\]"#
    )
    /// Filters out translator credits and production metadata lines inside NetEase `tlyric`.
    private static let noiseLine = LyricsRegex(
        #"^(?:作词|作詞|作曲|编曲|編曲|制作人?|製作人?|翻译|翻譯|译者|譯者|校对|校對|润色|潤色|统筹|統籌|后期|後期|混音|母带|母帶|出品|发行|發行|监制|監製|策划|策劃|by)\s*[:：]|^/+$"#,
        caseInsensitive: true,
        fallback: #"^(?:翻译|翻譯|作词|作詞|作曲|by)\s*[:：]"#
    )
    private static let hansToHant = StringTransform(rawValue: "Hans-Hant")

    private let http: LyricsHTTP

    init(http: LyricsHTTP) {
        self.http = http
    }

    /// Searches NetEase for `metadata`, fetches `tlyric` + `lrc`, aligns translations to `lines`/`slots`,
    /// and returns `nil` immediately on miss, timeout (~2.2 s), or low alignment coverage (< 65%).
    func fetch(
        metadata: LyricsTranslationTrackMetadata,
        lines: [LyricLine],
        slots: [LyricsTranslator.TextSlot]
    ) async -> FetchResult? {
        let cleanTitle = LyricsTranslationTitleCleaner.cleanTitle(metadata.title)
        let primaryArtist = LyricsTranslationTitleCleaner.cleanPrimaryArtist(metadata.artist)
        guard !cleanTitle.kIsBlank else { return nil }
        let editionStripped = LyricsTranslationTitleCleaner.wasEditionStripped(raw: metadata.title, cleaned: cleanTitle)

        let fetched: FetchResult? = (try? await withLyricsDeadline(Self.totalDeadline) { () async throws -> FetchResult? in
            let keyword = [cleanTitle, primaryArtist].filter { !$0.kIsBlank }.joined(separator: " ")
            guard let hits = await self.search(keyword: keyword), !hits.isEmpty else { return nil }

            let expectedArtists = [primaryArtist, metadata.artist.artistForLyricsSearch].filter { !$0.kIsBlank }
            let cleanTitleCore = LyricsValidation.normalizedCore(cleanTitle)
            let ranked = Self.rankCandidates(
                hits,
                cleanTitleCore: cleanTitleCore,
                expectedArtists: expectedArtists,
                durationMs: metadata.durationMs,
                allowLooseDuration: editionStripped
            )

            for hit in ranked.prefix(2) {
                guard !Task.isCancelled else { return nil }
                guard let pair = await self.fetchLyricPair(songId: hit.id) else { continue }
                guard !pair.translated.isEmpty else { continue }
                if let aligned = Self.align(
                    neteaseOriginal: pair.original,
                    neteaseTranslated: pair.translated,
                    lines: lines,
                    slots: slots
                ) {
                    return FetchResult(
                        songId: hit.id,
                        songName: hit.name,
                        slotTranslations: aligned.slotTranslations,
                        matchedCount: aligned.matchedCount,
                        totalCount: slots.count
                    )
                }
            }
            return nil
        }) ?? nil
        return fetched
    }

    // MARK: - NetEase HTTP

    private func search(keyword: String) async -> [NetEaseProvider.SearchHit]? {
        let url = LyricsURL.make(Self.searchURL, [
            ("s", keyword),
            ("type", "1"),
            ("offset", "0"),
            ("limit", "6"),
        ])
        guard let body = await http.get(url, headers: Self.headers, deadline: Self.requestDeadline) else { return nil }
        return NetEaseProvider.parseSearch(body)
    }

    private func fetchLyricPair(songId: Int) async -> (original: [TimedEntry], translated: [TimedEntry])? {
        let url = LyricsURL.make(Self.lyricURL, [
            ("id", String(songId)),
            ("lv", "1"),
            ("tv", "1"),
            ("os", "pc"),
        ])
        guard let body = await http.get(url, headers: Self.headers, deadline: Self.requestDeadline) else { return nil }
        return Self.parseLyricPair(body)
    }

    static func parseLyricPair(_ body: String) -> (original: [TimedEntry], translated: [TimedEntry])? {
        guard let root = LyricsJSON.parse(body)?.object else { return nil }
        guard let tlyricRaw = root["tlyric"]?["lyric"]?.content, !tlyricRaw.kIsBlank else { return nil }
        let translated = parseMultiTimestampLRC(tlyricRaw)
        guard translated.count >= 3 else { return nil }
        let original = (root["lrc"]?["lyric"]?.content).map(parseMultiTimestampLRC) ?? []
        return (original, translated)
    }

    /// Parses NetEase LRC expanding lines with multiple timestamps (e.g. `[00:32.86][01:45.10]譯文`)
    /// into separate sorted entries and stripping credit/noise lines.
    static func parseMultiTimestampLRC(_ lrc: String) -> [TimedEntry] {
        var entries: [TimedEntry] = []
        for rawLine in lrc.kLines {
            let matches = lrcStamp.allMatches(in: rawLine)
            guard !matches.isEmpty else { continue }
            guard let last = matches.last else { continue }
            let text = rawLine.kSubstring(from: last.end).kTrimmed
            guard !text.kIsBlank, !noiseLine.containsMatch(in: text) else { continue }
            for match in matches {
                let ms = LRCFormat.milliseconds(match.groupValues[1], match.groupValues[2], match.groupValues[3])
                entries.append(TimedEntry(timeMs: ms, text: text))
            }
        }
        return entries.sorted { $0.timeMs < $1.timeMs }
    }

    // MARK: - Candidate validation & ranking

    private static func rankCandidates(
        _ hits: [NetEaseProvider.SearchHit],
        cleanTitleCore: String,
        expectedArtists: [String],
        durationMs: Int,
        allowLooseDuration: Bool
    ) -> [NetEaseProvider.SearchHit] {
        let durationToleranceSec = allowLooseDuration ? 75 : 15
        let valid = hits.filter { hit in
            let artistOK = LyricsValidation.matchesArtist(returnedArtist: hit.artistsJoined, expectedArtists: expectedArtists)
            guard artistOK else { return false }

            let hitCleanCore = LyricsValidation.normalizedCore(LyricsTranslationTitleCleaner.cleanTitle(hit.name))
            let titleOK = !cleanTitleCore.isEmpty && !hitCleanCore.isEmpty
                && (hitCleanCore == cleanTitleCore || hitCleanCore.contains(cleanTitleCore) || cleanTitleCore.contains(hitCleanCore))
            guard titleOK else { return false }

            if durationMs > 0, hit.durationMs > 0 {
                let diffSec = abs(hit.durationMs - durationMs) / 1_000
                if diffSec > durationToleranceSec { return false }
            }
            return true
        }
        return valid.sorted { lhs, rhs in
            let lCore = LyricsValidation.normalizedCore(LyricsTranslationTitleCleaner.cleanTitle(lhs.name))
            let rCore = LyricsValidation.normalizedCore(LyricsTranslationTitleCleaner.cleanTitle(rhs.name))
            let lExact = lCore == cleanTitleCore ? 0 : 1
            let rExact = rCore == cleanTitleCore ? 0 : 1
            if lExact != rExact { return lExact < rExact }
            if durationMs > 0 {
                let lDiff = lhs.durationMs > 0 ? abs(lhs.durationMs - durationMs) : Int.max
                let rDiff = rhs.durationMs > 0 ? abs(rhs.durationMs - durationMs) : Int.max
                if lDiff != rDiff { return lDiff < rDiff }
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Timestamp + Text Alignment & Hans-Hant

    /// Aligns NetEase `tlyric` entries onto our currently loaded `lines`/`slots`:
    /// 1. Pairs NetEase `lrc` + `tlyric` by timestamp (`±60 ms`) to build a normalized text lookup
    ///    and compute the median global timestamp offset between the playing track and NetEase.
    /// 2. Pass 1: Offset-compensated timestamp matching (`±1,000 ms`, monotonic non-stealing).
    /// 3. Pass 2: Normalized original-text matching for Live/Remix shifted verses or plain lyrics.
    /// 4. Quality gate: Requires >= 65% Chinese coverage (and >= 3 matched lines), then converts
    ///    every matched line from Simplified to Traditional Chinese (`Hans-Hant`).
    static func align(
        neteaseOriginal: [TimedEntry],
        neteaseTranslated: [TimedEntry],
        lines: [LyricLine],
        slots: [LyricsTranslator.TextSlot]
    ) -> (slotTranslations: [String?], matchedCount: Int)? {
        guard !slots.isEmpty, !neteaseTranslated.isEmpty else { return nil }

        // Build NetEase original -> translated text dictionary and timestamp anchors.
        var origTextToChinese: [String: String] = [:]
        var origAnchors: [String: [Int]] = [:]
        if !neteaseOriginal.isEmpty {
            var transCursor = 0
            for orig in neteaseOriginal {
                let norm = LyricsValidation.normalizedCore(orig.text)
                guard norm.count >= 2 else { continue }
                origAnchors[norm, default: []].append(orig.timeMs)
                // Advance cursor near `orig.timeMs`.
                while transCursor + 1 < neteaseTranslated.count,
                      neteaseTranslated[transCursor + 1].timeMs <= orig.timeMs + 60 {
                    transCursor += 1
                }
                let bestIdx = nearestIndex(in: neteaseTranslated, around: transCursor, targetMs: orig.timeMs, maxDiffMs: 120)
                if let bestIdx {
                    let cn = neteaseTranslated[bestIdx].text
                    if origTextToChinese[norm] == nil, containsChinese(cn) {
                        origTextToChinese[norm] = cn
                    }
                }
            }
        }

        let isSynced = lines.contains { $0.timeMs > 0 }
        let medianOffsetMs = isSynced
            ? computeMedianOffsetMs(lines: lines, slots: slots, origAnchors: origAnchors)
            : 0

        var matched: [String?] = Array(repeating: nil, count: slots.count)
        var usedTransIndices = Set<Int>()
        var chineseMatches = 0

        // Pass 1: Offset-compensated timestamp alignment for synced lyrics.
        if isSynced {
            for (slotIdx, slot) in slots.enumerated() where !slot.sectionHeader {
                let line = lines[slot.lineIndex]
                let lineTimeMs = slot.background ? (line.background?.timeMs ?? line.timeMs) : line.timeMs
                guard lineTimeMs > 0 || slot.lineIndex == 0 else { continue }
                let targetMs = lineTimeMs - medianOffsetMs
                if let idx = nearestUnusedIndex(
                    in: neteaseTranslated,
                    targetMs: targetMs,
                    maxDiffMs: 1_000,
                    used: usedTransIndices
                ) {
                    let candidate = neteaseTranslated[idx].text
                    if containsChinese(candidate) {
                        matched[slotIdx] = toTraditionalChinese(candidate)
                        usedTransIndices.insert(idx)
                        chineseMatches += 1
                    }
                }
            }
        }

        // Pass 2: Normalized original-text fallback (covers Live/Remix timing shifts & plain lyrics).
        if !origTextToChinese.isEmpty {
            for (slotIdx, slot) in slots.enumerated() where matched[slotIdx] == nil && !slot.sectionHeader {
                let norm = LyricsValidation.normalizedCore(slot.text)
                guard norm.count >= 2 else { continue }
                if let cn = origTextToChinese[norm] {
                    matched[slotIdx] = toTraditionalChinese(cn)
                    chineseMatches += 1
                }
            }
        }

        let translatableSlots = slots.filter { !$0.sectionHeader && hasTranslatableLetters($0.text) }.count
        let denominator = max(translatableSlots, 1)
        guard chineseMatches >= 3, chineseMatches * 100 >= denominator * 65 else {
            return nil
        }
        return (matched, chineseMatches)
    }

    private static func computeMedianOffsetMs(
        lines: [LyricLine],
        slots: [LyricsTranslator.TextSlot],
        origAnchors: [String: [Int]]
    ) -> Int {
        guard !origAnchors.isEmpty else { return 0 }
        var diffs: [Int] = []
        diffs.reserveCapacity(slots.count)
        for slot in slots where !slot.background && !slot.sectionHeader {
            let lineMs = lines[slot.lineIndex].timeMs
            guard lineMs > 0 else { continue }
            let norm = LyricsValidation.normalizedCore(slot.text)
            guard norm.count >= 4, let stamps = origAnchors[norm], !stamps.isEmpty else { continue }
            // Pick the anchor timestamp closest to `lineMs` (for repeated choruses).
            if let closest = stamps.min(by: { abs(lineMs - $0) < abs(lineMs - $1) }) {
                let diff = lineMs - closest
                if abs(diff) <= 25_000 {
                    diffs.append(diff)
                }
            }
        }
        guard diffs.count >= 3 else { return 0 }
        diffs.sort()
        return diffs[diffs.count / 2]
    }

    private static func nearestIndex(in entries: [TimedEntry], around hint: Int, targetMs: Int, maxDiffMs: Int) -> Int? {
        var bestIdx: Int?
        var bestDiff = maxDiffMs + 1
        let start = max(0, hint - 3)
        let end = min(entries.count - 1, hint + 3)
        if start <= end {
            for i in start...end {
                let diff = abs(entries[i].timeMs - targetMs)
                if diff < bestDiff {
                    bestDiff = diff
                    bestIdx = i
                }
            }
        }
        return bestIdx
    }

    private static func nearestUnusedIndex(
        in entries: [TimedEntry],
        targetMs: Int,
        maxDiffMs: Int,
        used: Set<Int>
    ) -> Int? {
        // Binary search for insertion point near `targetMs`.
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].timeMs < targetMs {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var bestIdx: Int?
        var bestDiff = maxDiffMs + 1
        let scanStart = max(0, lo - 4)
        let scanEnd = min(entries.count - 1, lo + 4)
        if scanStart <= scanEnd {
            for i in scanStart...scanEnd where !used.contains(i) {
                let diff = abs(entries[i].timeMs - targetMs)
                if diff < bestDiff {
                    bestDiff = diff
                    bestIdx = i
                }
            }
        }
        return bestIdx
    }

    static func toTraditionalChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        if let transformed = text.applyingTransform(hansToHant, reverse: false) {
            return transformed
        }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
        return mutable as String
    }

    private static func containsChinese(_ text: String) -> Bool {
        var han = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v) {
                han += 1
            }
        }
        return han >= 1
    }

    private static func hasTranslatableLetters(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }
}
