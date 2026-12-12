import BitChordCore
import Foundation

/// Word-by-word (YRC) and line-synced (LRC) lyrics from NetEase Cloud Music's public API.
///
/// Especially strong for Chinese, Japanese, Korean, and Asian releases where international
/// catalogues often miss or lack syllable timings. Every search hit is strictly validated against
/// artist name (localized or canonical English) and duration (±9 s) before downloading lyrics.
public struct NetEaseProvider: LyricsProvider {
    private static let searchURL = "https://music.163.com/api/search/get/web"
    private static let lyricURL = "https://interface3.music.163.com/api/song/lyric"
    private static let headers: [String: String] = [
        "Referer": "https://music.163.com/",
        "Origin": "https://music.163.com",
        "User-Agent": BitChordHTTP.UserAgent.chromeDesktop,
    ]
    private static let deadline: TimeInterval = 10

    private let http: LyricsHTTP

    public init(session: URLSession = BitChordHTTP.session) {
        http = LyricsHTTP(session: session)
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        let keyword = [request.title, request.artist].filter { !$0.kIsBlank }.joined(separator: " ")
        guard !keyword.kIsBlank else { return nil }
        guard let candidates = await search(keyword: keyword) else { return nil }

        let expectedArtists = request.expectedArtists
        let expectedMs = request.durationMs
        let valid = candidates
            .filter { candidate in
                LyricsValidation.matchesDuration(
                    returnedSeconds: candidate.durationMs > 0 ? candidate.durationMs / 1_000 : nil,
                    expectedDurationMs: expectedMs
                ) && LyricsValidation.matchesArtist(
                    returnedArtist: candidate.artistsJoined,
                    expectedArtists: expectedArtists
                )
            }
            .sorted { lhs, rhs in
                let lTitle = LyricsValidation.titleMatches(lhs.name, request: request) ? 0 : 1
                let rTitle = LyricsValidation.titleMatches(rhs.name, request: request) ? 0 : 1
                if lTitle != rTitle { return lTitle < rTitle }
                let lDiff = expectedMs > 0 ? abs(lhs.durationMs - expectedMs) : 0
                let rDiff = expectedMs > 0 ? abs(rhs.durationMs - expectedMs) : 0
                return lDiff < rDiff
            }

        for candidate in valid.prefix(3) {
            if let lines = await fetchLyrics(songId: candidate.id, expectedDurationMs: expectedMs) {
                return lines.answer
            }
        }
        return nil
    }

    struct SearchHit: Equatable {
        let id: Int
        let name: String
        let artistsJoined: String
        let durationMs: Int
    }

    private func search(keyword: String) async -> [SearchHit]? {
        let url = LyricsURL.make(Self.searchURL, [
            ("s", keyword),
            ("type", "1"),
            ("offset", "0"),
            ("limit", "8"),
        ])
        guard let body = await http.get(url, headers: Self.headers, deadline: Self.deadline) else { return nil }
        return Self.parseSearch(body)
    }

    static func parseSearch(_ body: String) -> [SearchHit]? {
        guard let songs = LyricsJSON.parse(body)?["result"]?["songs"]?.array else { return nil }
        return songs.compactMap { entry -> SearchHit? in
            guard let id = entry["id"]?.long, let name = entry["name"]?.content, !name.kIsBlank else { return nil }
            let artists = (entry["artists"]?.array ?? entry["ar"]?.array ?? [])
                .compactMap { $0["name"]?.content }
                .filter { !$0.kIsBlank }
                .joined(separator: ", ")
            let duration = entry["duration"]?.long ?? entry["dt"]?.long ?? 0
            return SearchHit(id: id, name: name, artistsJoined: artists, durationMs: duration)
        }
    }

    private func fetchLyrics(songId: Int, expectedDurationMs: Int) async -> [LyricLine]? {
        let url = LyricsURL.make(Self.lyricURL, [
            ("id", String(songId)),
            ("yv", "1"),
            ("lv", "1"),
            ("tv", "1"),
            ("rv", "1"),
            ("os", "pc"),
        ])
        guard let body = await http.get(url, headers: Self.headers, deadline: Self.deadline) else { return nil }
        return Self.parseLyrics(body, expectedDurationMs: expectedDurationMs)
    }

    static func parseLyrics(_ body: String, expectedDurationMs: Int) -> [LyricLine]? {
        guard let root = LyricsJSON.parse(body)?.object else { return nil }
        // 1. Prefer YRC (word-by-word karaoke timing)
        if let yrc = root["yrc"]?["lyric"]?.content, !yrc.kIsBlank {
            let parsed = KaraokeLRC.parse(yrc)
            if parsed.contains(where: \.isWordSynced),
               LyricsValidation.areUsableLines(parsed, expectedDurationMs: expectedDurationMs) {
                return parsed
            }
        }
        // 2. Fallback to standard LRC line-synced lyrics
        if let lrc = root["lrc"]?["lyric"]?.content, !lrc.kIsBlank {
            let parsed = LRCFormat.parse(lrc)
            if LyricsValidation.areUsableLines(parsed, expectedDurationMs: expectedDurationMs) {
                return parsed
            }
        }
        return nil
    }
}
