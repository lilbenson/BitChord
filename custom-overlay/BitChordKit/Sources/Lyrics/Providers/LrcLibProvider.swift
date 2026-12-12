import BitChordCore
import Foundation

/// Lyrics from LRCLIB — a free, key-less, community lyrics database.
///
/// Two calls: an exact `get` keyed on artist + title + duration, and a fuzzy `search` when
/// that misses (YouTube Music titles carry "(From ...)" and "| Official Video" noise that
/// the exact endpoint won't match). Results are line-synced `[mm:ss.xx]` LRC — LRCLIB has no
/// word-level timing, so highlighting is per line.
public struct LrcLibProvider: LyricsProvider {
    private static let base = "https://lrclib.net/api"
    /// Android sends these through the shared stream client, not the short lyrics deadline.
    private static let deadline: TimeInterval = 20

    private let http: LyricsHTTP

    public init(session: URLSession = BitChordHTTP.session) {
        http = LyricsHTTP(session: session)
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        try await lyrics(
            title: request.title,
            artist: request.artist,
            durationMs: request.durationMs,
            expectedArtists: request.expectedArtists
        )?.answer
    }

    /// Synced lyrics for a track, or nil when nothing usable is published.
    public func lyrics(
        title: String,
        artist: String,
        durationMs: Int,
        expectedArtists: [String] = []
    ) async throws -> [LyricLine]? {
        let cleanTitle = Self.clean(title)
        let cleanArtist = Self.clean(artist)
        let seconds = durationMs / 1000
        let artists = expectedArtists.isEmpty ? [artist] : expectedArtists

        let synced: String?
        if let exact = await exactMatch(cleanTitle, cleanArtist, seconds, expectedArtists: artists) {
            synced = exact
        } else {
            synced = await bestSearchHit(cleanTitle, cleanArtist, seconds, expectedArtists: artists)
        }
        guard let synced, let parsed = LRCFormat.parse(synced).nonEmpty,
              LyricsValidation.areUsableLines(parsed, expectedDurationMs: durationMs) else {
            return nil
        }
        return parsed
    }

    private func exactMatch(_ title: String, _ artist: String, _ seconds: Int, expectedArtists: [String]) async -> String? {
        let url = LyricsURL.make(Self.base + "/get", [
            ("track_name", title), ("artist_name", artist), ("duration", String(seconds)),
        ])
        guard let body = await get(url) else { return nil }
        return Self.syncedLyrics(inExactAnswer: body, seconds: seconds, expectedArtists: expectedArtists)
    }

    /// Fuzzy fallback. Strictly requires artist agreement (localized or canonical) and duration
    /// within ±9 seconds so a same-titled song by another artist is never returned.
    private func bestSearchHit(_ title: String, _ artist: String, _ seconds: Int, expectedArtists: [String]) async -> String? {
        let url = LyricsURL.make(Self.base + "/search", [("track_name", title), ("artist_name", artist)])
        guard let body = await get(url) else { return nil }
        return Self.bestSyncedLyrics(inSearchAnswer: body, seconds: seconds, expectedArtists: expectedArtists)
    }

    private func get(_ url: URL?) async -> String? {
        await http.get(url, headers: ["User-Agent": LyricsHTTP.agent], deadline: Self.deadline)
    }

    static func syncedLyrics(inExactAnswer body: String, seconds: Int = 0, expectedArtists: [String] = []) -> String? {
        guard let object = LyricsJSON.parse(body)?.object else { return nil }
        if object["instrumental"] == .bool(true) { return nil }
        if !expectedArtists.isEmpty, let artistName = object["artistName"]?.content,
           !LyricsValidation.matchesArtist(returnedArtist: artistName, expectedArtists: expectedArtists) {
            return nil
        }
        if seconds > 0, let duration = object["duration"]?.double,
           !LyricsValidation.matchesDuration(returnedSeconds: Int(duration.rounded()), expectedDurationMs: seconds * 1_000) {
            return nil
        }
        return object["syncedLyrics"]?.content
    }

    static func bestSyncedLyrics(inSearchAnswer body: String, seconds: Int, expectedArtists: [String] = []) -> String? {
        guard let hits = LyricsJSON.parse(body)?.array else { return nil }
        let synced = hits.compactMap(\.object).filter { hit in
            if hit["instrumental"] == .bool(true) { return false }
            guard let lyrics = hit["syncedLyrics"]?.content, !lyrics.kIsBlank else { return false }
            if !expectedArtists.isEmpty,
               !LyricsValidation.matchesArtist(returnedArtist: hit["artistName"]?.content, expectedArtists: expectedArtists) {
                return false
            }
            if seconds > 0, let duration = hit["duration"]?.double,
               !LyricsValidation.matchesDuration(returnedSeconds: Int(duration.rounded()), expectedDurationMs: seconds * 1_000) {
                return false
            }
            return true
        }
        return synced.kMinBy { abs(($0["duration"]?.double ?? 0) - Double(seconds)) }?["syncedLyrics"]?.content
    }

    /// YouTube Music titles are noisy — "(From "Raees")", "| Official Video", "(Lyrical)" —
    /// and LRCLIB matches on the plain song name.
    static func clean(_ value: String) -> String {
        let cleaned = LyricsRegex(#"[ \t\n\x0B\f\r]+"#).replacing(
            in: noise.replacing(in: value, with: " ").kSubstringBefore(" | "),
            with: " "
        ).kTrimmed
        return cleaned.kIsBlank ? value : cleaned
    }

    private static let noise = LyricsRegex(
        #"\((?:from|feat\.?|official|lyrical|video|audio|remix)[^)]*\)|\[[^\]]*\]|"#
            + #"\b(?:official (?:video|audio|music video)|lyrical|full song|4k video)\b"#,
        caseInsensitive: true
    )
}
