import Foundation

/// Java's `\s`: ASCII whitespace only (ICU's is Unicode-wide).
let javaSpace = #"[ \t\n\x0B\f\r]"#

extension String {
    /// A YouTube title, as a lyrics database would have indexed it.
    ///
    /// Strips featured-artist credits, MV/video upload tags, and movie/TV drama theme-song
    /// subtitles (e.g. `(《蜘蛛人：重返家園》電影中文主題曲)`, `（官方完整版）`, `【動態歌詞】`)
    /// while preserving recording-identity tags like `(Remix)`, `(Acoustic)`, `(Live)`.
    var forLyricsSearch: String {
        var name = self
        for pattern in LyricsQueryPatterns.credits { name = pattern.replacing(in: name, with: " ") }
        let cleaned = LyricsQueryPatterns.whitespace.replacing(in: name, with: " ")
            .kTrimmed
            .kTrimmingEnd([",", "-", "–", "—", "|"])
            .kTrimmed
        // A title that was *only* packaging is no title at all; better to ask with what we
        // were given than with nothing.
        return cleaned.kIsBlank ? kTrimmed : cleaned
    }

    /// Trims " - Topic" (and localized topic/VEVO suffixes) off auto-generated YouTube channels.
    var artistForLyricsSearch: String {
        var value = kTrimmed
        for suffix in [" - Topic", " – Topic", " — Topic", " - 主題", " - 主题"] {
            if value.count > suffix.count, value.lowercased().hasSuffix(suffix.lowercased()) {
                let candidate = String(value.dropLast(suffix.count)).kTrimmed
                if !candidate.kIsBlank { value = candidate }
            }
        }
        return value
    }
}

private enum LyricsQueryPatterns {
    static let whitespace = LyricsRegex(#"[\s\u3000\p{Zs}]+"#, fallback: javaSpace + "+")

    static let credits: [LyricsRegex] = [
        // Bracketed credits: (feat. X), [ft. X], (with X), full-width （feat. X）.
        LyricsRegex(
            #"[ \t\u3000]*[(\[（【][ \t\u3000]*(?:feat|ft|featuring|with)\b[^)\]）】]*[)\]）】]"#,
            caseInsensitive: true
        ),
        // The same, unbracketed and running to the end of the title.
        LyricsRegex(javaSpace + #"+(feat|ft|featuring)\.?"# + javaSpace + "+.*$", caseInsensitive: true),
        // Movie / TV drama / theme-song bracketed subtitles, e.g.
        // `(《蜘蛛人：重返家園》電影中文主題曲)`, `（電視劇...片尾曲）`, `(From the Motion Picture ...)`.
        LyricsRegex(
            #"[ \t\u3000]*[(\[（【][^)\]）】]*(?:《[^》]*》|電影|电影|電視劇|电视剧|偶像劇|偶像剧|動畫|动画|影集|主題曲|主题曲|片尾曲|片頭曲|片头曲|插曲|宣傳曲|宣传曲|推廣曲|推广曲|原聲帶|原声带|from\s+the\s+(?:motion\s+picture|film|movie|series)|original\s+motion\s+picture)[^)\]）】]*[)\]）】]"#,
            caseInsensitive: true
        ),
        // Bracketed MV / lyrics / upload quality labels (English & CJK, half-width & full-width).
        LyricsRegex(
            #"[ \t\u3000]*[(\[（【][ \t\u3000]*(?:(?:official[ \t]*)?(?:music[ \t]*)?(?:video|audio|visuali[sz]er|lyrics?[ \t]*video|lyrics?|m/?v|pv|hd|hq|4k|full[ \t]*song)|official|官方[^)\]）】]*|完整版[^)\]）】]*|動態歌詞[^)\]）】]*|动态歌词[^)\]）】]*|歌詞版|歌词版|純享版|纯享版|高畫質[^)\]）】]*|高清[^)\]）】]*|中文字幕|字幕版|無損[^)\]）】]*|无损[^)\]）】]*|高音質|高音质)[ \t\u3000]*[)\]）】]"#,
            caseInsensitive: true
        ),
        // Unbracketed MV / movie theme-song suffixes.
        LyricsRegex(
            #"(?:\bofficial\s+(?:music\s+video|lyrics?\s+video|m/?v|video|audio|visualizer)\b|\b(?:music\s+video|lyrics?\s+video|m/v)\b|《[^》]*》\s*(?:電影|电影|電視劇|电视剧|動畫|动画)?\s*(?:中文|華語|华语|官方)?\s*(?:主題曲|主题曲|片尾曲|片頭曲|片头曲|插曲|宣傳曲|宣传曲)?|官方\s*(?:完整版\s*(?:m/?v)?|音樂錄影帶|音乐录影带|m/?v|版)|動態歌詞版?|动态歌词版?|歌詞版|歌词版|純享版|纯享版)"#,
            caseInsensitive: true
        ),
    ]
}

// MARK: - Strict Artist / Duration / Instrumental Validation

/// Guards lyrics providers against returning another artist's same-titled song, a grossly
/// mismatched duration, or a fake 1-line "純音樂，請欣賞 / Instrumental" placeholder.
enum LyricsValidation {
    /// Maximum tolerated difference between a candidate track's length and the playing track.
    static let durationToleranceSeconds = 9

    private static let traditionalToSimplified = StringTransform(rawValue: "Traditional-Simplified")
    private static let nonAlnum = LyricsRegex(#"[^\p{L}\p{N}]"#, fallback: #"[^a-zA-Z0-9]"#)
    private static let wordSplit = LyricsRegex(#"[\s\u3000\p{Zs}.·・]+"#, fallback: #"[\s.]+"#)
    private static let artistSep = LyricsRegex(
        #"\s*(?:[,&/;·|、，／＆・]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#,
        caseInsensitive: true,
        fallback: #"\s*[,&/;·|]\s*"#
    )
    private static let instrumentalStubPattern = LyricsRegex(
        #"^(?:纯音乐|純音樂|instrumental|music only|no lyrics|暂无歌词|暫無歌詞|此歌曲为没有填词的纯音乐|此歌曲為沒有填詞的純音樂)"#,
        caseInsensitive: true
    )

    static func normalizeScript(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !$0.isASCII }) else { return text }
        return text.applyingTransform(traditionalToSimplified, reverse: false) ?? text
    }

    static func normalizedCore(_ text: String) -> String {
        nonAlnum.replacing(in: normalizeScript(text.lowercased()), with: "")
    }

    /// Breaks an artist credit string into normalized per-artist word lists (matching
    /// Traditional & Simplified Chinese and preserving non-ASCII single-character tokens).
    static func artistTokens(_ credit: String) -> Set<[String]> {
        let normalized = normalizeScript(credit.lowercased())
        return Set(
            artistSep.split(normalized)
                .map { name in
                    wordSplit.split(name)
                        .map { nonAlnum.replacing(in: $0, with: "") }
                        .filter { !$0.isEmpty && ($0.count > 1 || $0.unicodeScalars.contains { !$0.isASCII }) }
                }
                .filter { !$0.isEmpty }
        )
    }

    /// True when `returnedArtist` shares at least one credited artist with ANY expected artist
    /// (localized display artist or canonical `hl=en` artist).
    static func matchesArtist(returnedArtist: String?, expectedArtists: [String]) -> Bool {
        let nonBlankExpected = expectedArtists.filter { !$0.kIsBlank }
        guard !nonBlankExpected.isEmpty else { return true }
        guard let returned = returnedArtist, !returned.kIsBlank else { return false }
        let have = artistTokens(returned)
        if have.isEmpty { return false }
        let haveJoined = normalizedCore(returned)
        for expected in nonBlankExpected {
            let want = artistTokens(expected)
            if want.contains(where: { w in have.contains { h in runOf(w, h) || runOf(h, w) } }) {
                return true
            }
            let wantJoined = normalizedCore(expected)
            if wantJoined.count >= 2, haveJoined.count >= 2,
               haveJoined == wantJoined || haveJoined.contains(wantJoined) || wantJoined.contains(haveJoined) {
                return true
            }
        }
        return false
    }

    /// True when `returnedSeconds` is within ±9 seconds of `expectedDurationMs` (or when either
    /// side did not declare a duration).
    static func matchesDuration(returnedSeconds: Int?, expectedDurationMs: Int, toleranceSeconds: Int = durationToleranceSeconds) -> Bool {
        guard expectedDurationMs > 0, let got = returnedSeconds, got > 0 else { return true }
        let wanted = expectedDurationMs / 1_000
        return abs(got - wanted) <= toleranceSeconds
    }

    /// True when `returnedTitle` matches either the request's cleaned primary or alternate title.
    static func titleMatches(_ returnedTitle: String?, request: LyricsProviderRequest) -> Bool {
        guard let returned = returnedTitle, !returned.kIsBlank else { return false }
        let gotCore = normalizedCore(returned.forLyricsSearch)
        guard !gotCore.isEmpty else { return false }
        let targets = [request.title, request.alternateTitle].compactMap { $0 }.map { normalizedCore($0.forLyricsSearch) }
        return targets.contains { !$0.isEmpty && ($0 == gotCore || gotCore.contains($0) || $0.contains(gotCore)) }
    }

    /// Rejects empty answers, fake 1-line "純音樂，請欣賞 / Instrumental" placeholders (so other
    /// providers are still tried before assuming a track is instrumental), and synced lyrics whose
    /// timestamps wildly exceed the track's total duration.
    static func areUsableLines(_ lines: [LyricLine], expectedDurationMs: Int) -> Bool {
        let nonBlank = lines.filter { !$0.text.kIsBlank }
        guard !nonBlank.isEmpty else { return false }
        if nonBlank.count <= 2 {
            let allStubs = nonBlank.allSatisfy { line in
                let trimmed = line.text.kTrimmed
                return instrumentalStubPattern.containsMatch(in: trimmed)
            }
            if allStubs { return false }
        }
        // If synced lyrics overshoot the song's total length by more than 20 seconds, they belong
        // to a different song or extended mix.
        if expectedDurationMs > 30_000, let maxStamp = nonBlank.map(\.timeMs).max(), maxStamp > 0 {
            if maxStamp > expectedDurationMs + 20_000 { return false }
        }
        return true
    }

    private static func runOf(_ outer: [String], _ inner: [String]) -> Bool {
        guard !inner.isEmpty, inner.count <= outer.count else { return false }
        return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
    }
}
