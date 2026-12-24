import Foundation
import BitChordCore

// Ports data/sources/TrackMatcher.kt, rule for rule.

/// Decides whether one catalogue's track is the same recording as another's, and what to ask that
/// catalogue for in the first place.
///
/// Both failure modes are silent:
/// - **Too loose** and the wrong recording plays under the right title — a cover, a remix, an
///   hour-long loop — with nothing on screen to say so.
/// - **Too strict** and the source the user configured is quietly never used, which is what
///   a title with a `(From "<film>")` suffix and one credited singer does against a catalogue
///   holding the same audio under the bare title and both singers of the duet.
///
/// The way out of both is to be explicit about *which part of a title carries identity*. A title is
/// taken apart into its words (must agree exactly), its version markers — remix, live, acoustic
/// (must agree exactly, both directions) — and its context, everything thrown away with the
/// brackets (never a veto, only a tie-break). Artist and runtime are then checked against that.
public enum TrackMatcher {

    /// What a cross-source match is made on.
    public struct Target: Hashable, Sendable {
        public var title: String
        public var artist: String
        /// Runtime in whole seconds; nil when the queue row never carried one.
        public var durationSec: Int?
        /// Release name, when the queue knows it. Separates catalogue collisions.
        public var album: String?
        /// Explicit/clean edition; nil when the originating catalogue did not say.
        public var isExplicit: Bool?
        /// Music-video timing includes visual intros/outros that catalogue audio omits.
        public var isVideo: Bool
        /// Optional YouTube `videoId` so resolvers can look up canonical (`hl=en`) metadata when
        /// localized (`hl=zh-TW`) display names differ from international catalogues.
        public var videoId: String?
        /// Optional canonical (`hl=en` / original) title paired with ``title``.
        public var alternateTitle: String?
        /// Optional canonical (`hl=en` / original) artist paired with ``artist``.
        public var alternateArtist: String?
        /// Optional YouTube Music artist channel `browseId` (e.g. `UC...`) for cross-language
        /// artist identity matching (`Mariah Carey` <-> `瑪麗亞凱莉`).
        public var artistId: String?
        /// Optional list of all credited artist `browseId`s on multi-artist tracks.
        public var artistIds: [String]
        /// Preferred lossless edition (Explicit vs Clean) when the source track does not carry an
        /// authoritative `[E]` badge or Clean marker.
        public var editionPreference: LosslessEditionPreference
        /// Optional artwork thumbnail URL for background perceptual-hash cover verification when
        /// localized artist names differ across languages.
        public var thumbnailUrl: String?

        public init(
            _ title: String,
            _ artist: String = "",
            durationSec: Int? = nil,
            album: String? = nil,
            isExplicit: Bool? = nil,
            isVideo: Bool = false,
            videoId: String? = nil,
            alternateTitle: String? = nil,
            alternateArtist: String? = nil,
            artistId: String? = nil,
            artistIds: [String] = [],
            editionPreference: LosslessEditionPreference = .explicitFirst,
            thumbnailUrl: String? = nil
        ) {
            self.title = title
            self.artist = artist
            self.durationSec = durationSec
            self.album = album
            self.isExplicit = isExplicit
            self.isVideo = isVideo
            self.videoId = videoId
            self.alternateTitle = alternateTitle
            self.alternateArtist = alternateArtist
            self.artistId = artistId
            self.artistIds = artistIds
            self.editionPreference = editionPreference
            self.thumbnailUrl = thumbnailUrl
        }

        /// Whether the display title or artist carries non-ASCII characters (e.g., translated
        /// Chinese/Japanese/Korean artist names from `hl=zh-TW`).
        public var hasNonASCIIMetadata: Bool {
            title.unicodeScalars.contains { !$0.isASCII } || artist.unicodeScalars.contains { !$0.isASCII }
        }

        /// Returns a copy enriched with canonical (`hl=en`) metadata when it adds new information.
        public func withCanonical(_ canonical: CanonicalTrackInfo) -> Target {
            var copy = self
            if canonical.title.nonBlank != nil, canonical.title.caseInsensitiveCompare(title) != .orderedSame {
                copy.alternateTitle = canonical.title
            }
            if canonical.artist.nonBlank != nil, canonical.artist.caseInsensitiveCompare(artist) != .orderedSame {
                copy.alternateArtist = canonical.artist
            }
            if copy.durationSec == nil, let sec = canonical.durationSeconds, sec > 0 {
                copy.durationSec = sec
            }
            return copy
        }
    }

    public static func targetOf(_ song: Song) -> Target {
        Target(
            song.title,
            song.artist,
            durationSec: secondsOf(song.durationText),
            album: song.albumName,
            isExplicit: song.isExplicit,
            isVideo: song.isVideo,
            videoId: song.videoId,
            artistId: song.artistId,
            artistIds: song.artistIds ?? (song.artistId.map { [$0] } ?? []),
            thumbnailUrl: song.thumbnailUrl
        )
    }

    // MARK: Asking

    /// A structured search query emitted in 3-tier priority order so addons receive the right
    /// title/artist hints (specifically an empty artist hint on Tier-3 pure-title fallback).
    public struct SearchQuery: Hashable, Sendable {
        public let query: String
        public let titleHint: String
        public let artistHint: String
        public let isTitleOnly: Bool

        public init(query: String, titleHint: String, artistHint: String, isTitleOnly: Bool) {
            self.query = query
            self.titleHint = titleHint
            self.artistHint = artistHint
            self.isTitleOnly = isTitleOnly
        }
    }

    /// True when `text` contains any CJK / Han / Kana / Hangul character.
    public static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, // Hiragana & Katakana
                 0x3400...0x4DBF, // CJK Extension A
                 0x4E00...0x9FFF, // CJK Unified Ideographs
                 0xAC00...0xD7AF, // Hangul Syllables
                 0xF900...0xFAFF: // CJK Compatibility Ideographs
                return true
            default:
                return false
            }
        }
    }

    /// True when the song title is non-CJK (e.g. English) while the artist name contains CJK
    /// characters (e.g. `If You Could See Me Now · 手創樂團`), strongly indicating a localized
    /// artist translation that should prefer canonical `hl=en / gl=US` metadata first.
    public static func hasLocalizedArtistWithLatinTitle(title: String, artist: String) -> Bool {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedArtist.isEmpty else { return false }
        return !containsCJK(trimmedTitle) && containsCJK(trimmedArtist)
    }

    /// Structured 3-tier search plan for lossless sources:
    /// 1. **Tier 1 (Canonical English / original artist)**: `<cleanTitle> <canonicalArtist>` when
    ///    canonical `hl=en / gl=US` metadata restored an original artist/title (e.g. `The Script`).
    /// 2. **Tier 2 (Original keyword)**: `<cleanTitle> <originalArtist>` (plus Simplified Chinese
    ///    variant when Traditional/Simplified differ).
    /// 3. **Tier 3 (Title-only fallback)**: `<cleanTitle>` with an empty `artistHint` so addons
    ///    do not filter out the international release on a localized artist string.
    public static func searchQueries(_ target: Target) -> [SearchQuery] {
        let titleParts = parseTitle(target.title, artist: target.artist)
        let title = (titleParts.words + titleParts.versions).joined(separator: " ")
        let bare = titleParts.words.joined(separator: " ")
        let altParts = target.alternateTitle.map { parseTitle($0, artist: target.alternateArtist ?? target.artist) }
        let altTitle = altParts.map { ($0.words + $0.versions).joined(separator: " ") } ?? ""
        let altBare = altParts.map { $0.words.joined(separator: " ") } ?? ""
        let artist = primaryArtist(target.artist)
        let altArtist = target.alternateArtist.map { primaryArtist($0) } ?? ""
        let cleanTitleHint = stripRetryNoise(from: target.title).nonBlank ?? target.title
        let bareTitleHint = stripAllBrackets(from: target.title).nonBlank ?? cleanTitleHint
        let cleanAltTitleHint = target.alternateTitle.flatMap { stripRetryNoise(from: $0).nonBlank } ?? cleanTitleHint
        let bareAltTitleHint = target.alternateTitle.flatMap { stripAllBrackets(from: $0).nonBlank } ?? bareTitleHint
        let cleanArtistHint = primaryArtistPreservingCase(target.artist)
        let cleanAltArtistHint = target.alternateArtist.map { primaryArtistPreservingCase($0) } ?? cleanArtistHint
        let hasVerboseSuffix = hasVerboseBracketedSuffix(target.title, parsed: titleParts)
        let hasVerboseAltSuffix = target.alternateTitle.flatMap { alt in
            altParts.map { hasVerboseBracketedSuffix(alt, parsed: $0) }
        } ?? false

        var list: [SearchQuery] = []
        var titleOnlyQueue: [SearchQuery] = []

        func appendUnique(_ item: SearchQuery, toTitleOnly: Bool) {
            let trimmed = item.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let existsInList = list.contains(where: { $0.query.caseInsensitiveCompare(trimmed) == .orderedSame })
            let existsInTitleOnly = titleOnlyQueue.contains(where: { $0.query.caseInsensitiveCompare(trimmed) == .orderedSame })
            guard !existsInList && !existsInTitleOnly else { return }
            let normalized = SearchQuery(
                query: trimmed,
                titleHint: item.titleHint,
                artistHint: item.artistHint,
                isTitleOnly: item.isTitleOnly
            )
            if toTitleOnly {
                titleOnlyQueue.append(normalized)
            } else {
                list.append(normalized)
            }
        }

        func appendWithArtist(_ t: String, _ a: String, titleHint: String, artistHint: String) {
            guard t.nonBlank != nil else { return }
            if a.nonBlank != nil {
                appendUnique(
                    SearchQuery(query: "\(t) \(a)", titleHint: titleHint, artistHint: artistHint, isTitleOnly: false),
                    toTitleOnly: false
                )
            }
            appendUnique(
                SearchQuery(query: t, titleHint: titleHint, artistHint: "", isTitleOnly: true),
                toTitleOnly: true
            )
        }

        let canonicalTitle = altTitle.nonBlank ?? title
        let canonicalBare = altBare.nonBlank ?? bare
        let canonicalArtist = altArtist.nonBlank ?? artist
        let preferCanonicalFirst = (target.hasNonASCIIMetadata || hasLocalizedArtistWithLatinTitle(title: target.title, artist: target.artist))
            && (altTitle.nonBlank != nil || altArtist.nonBlank != nil)

        // Tier 1 & Tier 2: artist-qualified queries first.
        if preferCanonicalFirst {
            appendWithArtist(canonicalTitle, canonicalArtist, titleHint: cleanAltTitleHint, artistHint: cleanAltArtistHint)
            if altArtist.nonBlank != nil, title.nonBlank != nil, title != canonicalTitle {
                appendWithArtist(title, altArtist, titleHint: cleanTitleHint, artistHint: cleanAltArtistHint)
            }
            appendWithArtist(title, artist, titleHint: cleanTitleHint, artistHint: cleanArtistHint)
        } else {
            appendWithArtist(title, artist, titleHint: cleanTitleHint, artistHint: cleanArtistHint)
            if altTitle.nonBlank != nil || altArtist.nonBlank != nil {
                appendWithArtist(canonicalTitle, canonicalArtist, titleHint: cleanAltTitleHint, artistHint: cleanAltArtistHint)
            }
        }

        // Tier 2.5 (Bracket-stripped main title + artist): when the raw title carries verbose
        // bracketed suffixes such as `(Extended Version - Radio Edit)` or `(From "...")` that can
        // flood addon search boxes, retry with the clean bare main title + artist BEFORE falling
        // back to title-only queries.
        if hasVerboseSuffix, bare.nonBlank != nil, bare != title {
            if preferCanonicalFirst, canonicalArtist.nonBlank != nil {
                appendUnique(
                    SearchQuery(query: "\(canonicalBare) \(canonicalArtist)", titleHint: bareAltTitleHint, artistHint: cleanAltArtistHint, isTitleOnly: false),
                    toTitleOnly: false
                )
            }
            if artist.nonBlank != nil {
                appendUnique(
                    SearchQuery(query: "\(bare) \(artist)", titleHint: bareTitleHint, artistHint: cleanArtistHint, isTitleOnly: false),
                    toTitleOnly: false
                )
            }
        } else if hasVerboseAltSuffix, altBare.nonBlank != nil, altBare != altTitle, canonicalArtist.nonBlank != nil {
            appendUnique(
                SearchQuery(query: "\(altBare) \(canonicalArtist)", titleHint: bareAltTitleHint, artistHint: cleanAltArtistHint, isTitleOnly: false),
                toTitleOnly: false
            )
        }

        // Simplified Chinese fallback for Traditional (hl=zh-TW) metadata when scripts differ.
        if title.nonBlank != nil {
            let simplifiedTitle = normalizeScript(title)
            let simplifiedArtist = normalizeScript(artist)
            if simplifiedTitle != title || simplifiedArtist != artist {
                appendWithArtist(simplifiedTitle, simplifiedArtist, titleHint: simplifiedTitle, artistHint: simplifiedArtist)
            }
        }

        // Tier 3: pure title-only fallbacks strictly after artist-qualified queries.
        // When the title had a verbose bracketed suffix, put the clean bare main title first so
        // the title-only fallback does not feed long parenthetical tags into the addon search box.
        if hasVerboseSuffix, bare.nonBlank != nil, bare != title {
            let bareOnly = SearchQuery(query: bare, titleHint: bareTitleHint, artistHint: "", isTitleOnly: true)
            if !list.contains(where: { $0.query.caseInsensitiveCompare(bareOnly.query) == .orderedSame }) {
                list.append(bareOnly)
            }
        }
        for item in titleOnlyQueue {
            if !list.contains(where: { $0.query.caseInsensitiveCompare(item.query) == .orderedSame }) {
                list.append(item)
            }
        }
        return list
    }

    /// Title-first 2-stage search plan for lossless addons (e.g. Muzo Data):
    /// 1. **Stage 1 (Title-first)**: queries the clean song title alone (`?q=<title>`) first so
    ///    localized artists (`席亞拉`), strict artist-field mismatches (`sucker Jonas Brothers`),
    ///    and parenthetical subtitles (`MONTERO (Call Me By Your Name)`) hit in 1 request while
    ///    strict local matching still verifies artist / cover / non-remix rules.
    /// 2. **Stage 2 (Title + Artist fallback)**: if Stage 1 misses (e.g. generic 1-word titles
    ///    like `Sorry` or `Hello` crowded by other artists), falls back to `<cleanTitle> <artist>`
    ///    (canonical English artist first when available, skipping redundant Simplified CJK artist
    ///    queries on Latin-titled tracks).
    public static func losslessSearchQueries(_ target: Target) -> [SearchQuery] {
        let titleParts = parseTitle(target.title, artist: target.artist)
        let title = (titleParts.words + titleParts.versions).joined(separator: " ")
        let bare = titleParts.words.joined(separator: " ")
        let altParts = target.alternateTitle.map { parseTitle($0, artist: target.alternateArtist ?? target.artist) }
        let altTitle = altParts.map { ($0.words + $0.versions).joined(separator: " ") } ?? ""
        let altBare = altParts.map { $0.words.joined(separator: " ") } ?? ""
        let artist = primaryArtist(target.artist)
        let altArtist = target.alternateArtist.map { primaryArtist($0) } ?? ""
        let bareTitleHint = stripAllBrackets(from: target.title).nonBlank ?? target.title
        let bareAltTitleHint = target.alternateTitle.flatMap { stripAllBrackets(from: $0).nonBlank } ?? bareTitleHint
        let cleanArtistHint = primaryArtistPreservingCase(target.artist)
        let cleanAltArtistHint = target.alternateArtist.map { primaryArtistPreservingCase($0) } ?? cleanArtistHint
        let hasVerboseSuffix = hasVerboseBracketedSuffix(target.title, parsed: titleParts)
        let preferredTitle = (hasVerboseSuffix && bare.nonBlank != nil) ? bare : title
        let preferredAltTitle = (altBare.nonBlank != nil && altTitle != altBare) ? altBare : altTitle

        let canonicalTitle = preferredAltTitle.nonBlank ?? preferredTitle
        let canonicalArtist = altArtist.nonBlank ?? artist
        let preferCanonicalFirst = (target.hasNonASCIIMetadata || hasLocalizedArtistWithLatinTitle(title: target.title, artist: target.artist))
            && (altTitle.nonBlank != nil || altArtist.nonBlank != nil)

        var list: [SearchQuery] = []
        func appendUnique(_ query: String, titleHint: String, artistHint: String, isTitleOnly: Bool) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !list.contains(where: { $0.query.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                list.append(SearchQuery(
                    query: trimmed,
                    titleHint: titleHint,
                    artistHint: artistHint,
                    isTitleOnly: isTitleOnly
                ))
            }
        }

        // Stage 1: Clean song title ONLY first.
        if preferCanonicalFirst, canonicalTitle.nonBlank != nil {
            appendUnique(canonicalTitle, titleHint: bareAltTitleHint, artistHint: "", isTitleOnly: true)
        }
        if preferredTitle.nonBlank != nil {
            appendUnique(preferredTitle, titleHint: bareTitleHint, artistHint: "", isTitleOnly: true)
        }
        if bare.nonBlank != nil, bare != preferredTitle {
            appendUnique(bare, titleHint: bareTitleHint, artistHint: "", isTitleOnly: true)
        }
        if containsCJK(preferredTitle) {
            let simplifiedTitle = normalizeScript(preferredTitle)
            if simplifiedTitle != preferredTitle {
                appendUnique(simplifiedTitle, titleHint: simplifiedTitle, artistHint: "", isTitleOnly: true)
            }
        }

        // Stage 2: Title + Artist secondary fallback when title-only missed.
        if preferCanonicalFirst, canonicalTitle.nonBlank != nil, canonicalArtist.nonBlank != nil {
            appendUnique("\(canonicalTitle) \(canonicalArtist)", titleHint: bareAltTitleHint, artistHint: cleanAltArtistHint, isTitleOnly: false)
        }
        if preferredTitle.nonBlank != nil, artist.nonBlank != nil {
            appendUnique("\(preferredTitle) \(artist)", titleHint: bareTitleHint, artistHint: cleanArtistHint, isTitleOnly: false)
        }
        if bare.nonBlank != nil, bare != preferredTitle, artist.nonBlank != nil {
            appendUnique("\(bare) \(artist)", titleHint: bareTitleHint, artistHint: cleanArtistHint, isTitleOnly: false)
        }
        if !preferCanonicalFirst, canonicalTitle.nonBlank != nil, canonicalArtist.nonBlank != nil {
            appendUnique("\(canonicalTitle) \(canonicalArtist)", titleHint: bareAltTitleHint, artistHint: cleanAltArtistHint, isTitleOnly: false)
        }
        // Only add Simplified Chinese artist fallback when the title itself is CJK (never waste a
        // request querying Simplified Chinese translated artist names for English songs).
        if containsCJK(preferredTitle) {
            let simplifiedTitle = normalizeScript(preferredTitle)
            let simplifiedArtist = normalizeScript(artist)
            if (simplifiedTitle != preferredTitle || simplifiedArtist != artist), simplifiedArtist.nonBlank != nil {
                appendUnique("\(simplifiedTitle) \(simplifiedArtist)", titleHint: simplifiedTitle, artistHint: simplifiedArtist, isTitleOnly: false)
            }
        }
        return list
    }

    /// What to put to a source's search box, best query first.
    ///
    /// Emits queries in 3-tier order: canonical English (`title + canonicalArtist`) first when
    /// available for localized tracks, then original (`title + artist`), and finally pure clean
    /// title (`title`) as a fallback.
    public static func queries(_ target: Target) -> [String] {
        searchQueries(target).map(\.query)
    }

    /// The title with the packaging taken off, version markers kept.
    static func searchableTitle(_ title: String, artist: String = "") -> String {
        let parts = parseTitle(title, artist: artist)
        return (parts.words + parts.versions).joined(separator: " ")
    }

    /// Clean title for the manual lossless picker search box: strips verbose bracketed version /
    /// packaging clauses such as `(Extended Version - Radio Edit)` or `[Official Audio]` while
    /// preserving simple single-word takes like `(Acoustic)` or `(Live)`.
    static func pickerSearchableTitle(_ title: String, artist: String = "") -> String {
        let parts = parseTitle(title, artist: artist)
        if hasVerboseBracketedSuffix(title, parsed: parts), !parts.words.isEmpty {
            return parts.words.joined(separator: " ")
        }
        return (parts.words + parts.versions).joined(separator: " ")
    }

    /// Detects verbose bracketed suffixes (e.g. `(Extended Version - Radio Edit)`,
    /// `(From "Top Gun: Maverick")`, `[Official Audio]`) that carry 2+ version/edition tags or
    /// multi-word parenthetical packaging likely to break strict addon search boxes.
    static func hasVerboseBracketedSuffix(_ raw: String, parsed: TitleParts? = nil) -> Bool {
        let parts = parsed ?? parseTitle(raw)
        guard !parts.words.isEmpty else { return false }
        if parts.versions.count >= 2 { return true }
        let hasBracket = raw.contains("(") || raw.contains("[") || raw.contains("（") || raw.contains("【")
        guard hasBracket else { return false }
        let stripped = stripRetryNoise(from: raw)
        return !stripped.isEmpty && stripped.caseInsensitiveCompare(raw.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame
    }

    /// Strips every `(...)` / `（...）` / `[...]` / `【...】` bracketed clause using pure character
    /// scanning (zero regex) to obtain the clean main song title while preserving original casing.
    static func stripAllBrackets(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let openToClose: [Character: Character] = ["(": ")", "（": "）", "[": "]", "【": "】"]
        var result = ""
        var i = trimmed.startIndex
        while i < trimmed.endIndex {
            let ch = trimmed[i]
            if let closer = openToClose[ch] {
                var depth = 1
                var j = trimmed.index(after: i)
                var matchedEnd: String.Index?
                while j < trimmed.endIndex {
                    let cur = trimmed[j]
                    if cur == ch {
                        depth += 1
                    } else if cur == closer {
                        depth -= 1
                        if depth == 0 {
                            matchedEnd = j
                            break
                        }
                    }
                    j = trimmed.index(after: j)
                }
                if let endIdx = matchedEnd {
                    i = trimmed.index(after: endIdx)
                    continue
                }
            }
            result.append(ch)
            i = trimmed.index(after: i)
        }
        let collapsed = result
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·|/")))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed.isEmpty ? trimmed : collapsed
    }

    /// The first credited artist — who a catalogue most likely files the track under.
    static func primaryArtist(_ artist: String) -> String {
        (artistSeparators.split(artist.lowercased()).first ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// Produces a cleaned secondary retry target by stripping collaboration, soundtrack, remaster,
    /// and edition suffixes (e.g. `(合作演出：...)`, `(feat. ...)`, `[From ...]`, `(Remastered ...)`)
    /// and narrowing multi-artist strings to the primary artist. Returns `nil` when no meaningful
    /// simplification was possible so callers avoid redundant searches.
    public static func cleanedRetryTarget(_ target: Target) -> Target? {
        let cleanedTitle = stripRetryNoise(from: target.title)
        let cleanedArtist = primaryArtistPreservingCase(target.artist)
        let titleChanged = !cleanedTitle.isEmpty
            && cleanedTitle.caseInsensitiveCompare(target.title.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame
        let artistChanged = !cleanedArtist.isEmpty
            && cleanedArtist.caseInsensitiveCompare(target.artist.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame
        guard titleChanged || artistChanged else { return nil }
        var copy = target
        if !cleanedTitle.isEmpty { copy.title = cleanedTitle }
        if !cleanedArtist.isEmpty { copy.artist = cleanedArtist }
        if let alt = target.alternateTitle {
            let cleanedAlt = stripRetryNoise(from: alt)
            if !cleanedAlt.isEmpty { copy.alternateTitle = cleanedAlt }
        }
        if let altArtist = target.alternateArtist {
            let cleanedAltArtist = primaryArtistPreservingCase(altArtist)
            if !cleanedAltArtist.isEmpty { copy.alternateArtist = cleanedAltArtist }
        }
        return copy
    }

    private static let retryNoiseMarkers: [String] = [
        "合作演出", "合唱", "feat.", "feat ", "ft.", "ft ", "featuring", "with ",
        "from ", "netflix", "disney+", "hbo", "影集", "劇集", "剧集", "電視劇", "电视剧",
        "偶像劇", "偶像剧", "電影", "电影", "主題曲", "主题曲", "插曲", "片尾曲", "片頭曲", "片头曲",
        "remaster", "deluxe", "explicit", "clean", "official", "audio", "video",
        "mv", "m/v", "音樂錄影帶", "完整版", "高音質", "動態歌詞", "歌詞版", "歌词版", "官方",
        "hd", "4k", "lyric", "visualizer", "version", "ver.", "bonus", "edition", "anniversary",
        "single", "album", "ost", "soundtrack", "original motion picture",
        "extended", "radio edit", "radio mix", "original mix", "club mix", "single edit", "short edit", "reissue"
    ]

    /// Strips bracketed noise clauses `(...)` / `（...）` / `[...]` / `【...】` and trailing
    /// unbracketed `feat.` / `Official MV` / `- Remastered` tails using pure character scanning (zero regex).
    private static func stripRetryNoise(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let openToClose: [Character: Character] = ["(": ")", "（": "）", "[": "]", "【": "】"]
        var result = ""
        var i = trimmed.startIndex
        while i < trimmed.endIndex {
            let ch = trimmed[i]
            if let closer = openToClose[ch] {
                var depth = 1
                var j = trimmed.index(after: i)
                var matchedEnd: String.Index?
                while j < trimmed.endIndex {
                    let cur = trimmed[j]
                    if cur == ch {
                        depth += 1
                    } else if cur == closer {
                        depth -= 1
                        if depth == 0 {
                            matchedEnd = j
                            break
                        }
                    }
                    j = trimmed.index(after: j)
                }
                if let endIdx = matchedEnd {
                    let innerStart = trimmed.index(after: i)
                    let inner = String(trimmed[innerStart..<endIdx]).lowercased()
                    let isNoise = retryNoiseMarkers.contains { inner.contains($0) }
                    if !isNoise {
                        result.append(contentsOf: trimmed[i...endIdx])
                    }
                    i = trimmed.index(after: endIdx)
                    continue
                }
            }
            result.append(ch)
            i = trimmed.index(after: i)
        }

        // Strip unbracketed trailing collaboration / MV / remaster tails.
        let cutMarkers = [
            " feat.", " feat ", " ft.", " ft ", " featuring ", " 合作演出",
            " official music video", " official mv", " official video", " official audio",
            " official lyric video", " music video", " m/v", " | ",
            " - remaster", " - 20", " - 19", " - single", " - explicit", " - clean",
            " — remaster", " – remaster"
        ]
        let lowerResult = result.lowercased()
        var cutIndex = result.endIndex
        for marker in cutMarkers {
            if let range = lowerResult.range(of: marker), range.lowerBound < cutIndex {
                cutIndex = range.lowerBound
            }
        }
        let head = String(result[..<cutIndex])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—·|/")))
        let collapsed = head.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? trimmed : collapsed
    }

    private static func primaryArtistPreservingCase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let delimiters = [" feat.", " feat ", " ft.", " ft ", " featuring ", " & ", "、", "，", ", ", " x ", " × ", " / ", "合作演出"]
        let lower = trimmed.lowercased()
        var earliest = trimmed.endIndex
        for delim in delimiters {
            if let range = lower.range(of: delim), range.lowerBound < earliest {
                earliest = range.lowerBound
            }
        }
        let first = String(trimmed[..<earliest]).trimmingCharacters(in: .whitespacesAndNewlines)
        return first.isEmpty ? trimmed : first
    }

    /// Whether both credits name at least one of the same artists.
    public static func sharesArtist(_ wanted: String, _ got: String) -> Bool {
        let want = artistNames(wanted)
        let have = artistNames(got)
        return !want.isEmpty && !have.isEmpty && want.contains { w in have.contains { h in sameArtist(w, h) } }
    }

    /// Whether `got` matches EITHER the target's localized artist OR its canonical (`hl=en`) artist.
    public static func sharesArtist(_ target: Target, _ got: String) -> Bool {
        if sharesArtist(target.artist, got) { return true }
        if let alt = target.alternateArtist, sharesArtist(alt, got) { return true }
        return false
    }

    // MARK: Judging

    /// The best of `candidates` that is genuinely `target`, or nil. Best, not first: a search
    /// answers with the single, the album cut, a sped-up edit and a karaoke version in whatever
    /// order the backend likes, and the runtime and fuller credit break that tie.
    public static func best(_ candidates: [Song], _ target: Target) -> Song? {
        ranked(candidates, target).first
    }

    /// Strict multi-gate matcher for MV -> Official Album Audio conversion (`preferMusicOnly`):
    ///
    /// 1. **Title normalization**: strips promo/video/drama suffixes (`Official MV`, `HD`, `4K`,
    ///    `Lyrics`, `Netflix影集《...》片尾曲`, `電視劇《...》主題曲`) while preserving & tagging
    ///    version markers (`LIVE` / `現場` / `純享` / `伴奏` / `Instrumental` / `Acoustic` / `Remix`).
    /// 2. **Hard non-studio block**: immediately returns `nil` for TV/variety broadcast channels,
    ///    amateur covers, tributes, fan edits, or DJ edits.
    /// 3. **Full artist lineup verification (including duets/collabs)**: parses ALL credited singers
    ///    (e.g. `蔡依林 X 韋禮安` -> both artists required) and requires the candidate album track to
    ///    contain EVERY credited artist via normalized exact match (never solo-matching a duet, and
    ///    never substring-matching `Wham!` -> `DJ Wham Bam` or accepting added DJ/Cover/Tribute).
    /// 4. **Strict version-tag parity**: studio MVs only match studio album tracks; `LIVE`/`現場`/
    ///    `純享`/`伴奏`/`Acoustic`/`Remix` MVs ONLY match an official album track (`albumId != nil`)
    ///    with the EXACT same version tag set and complete artist lineup.
    /// 5. **Bidirectional duration guard**: strictly rejects missing duration, `< 45 s`, `< 65%` of
    ///    original duration, or `> 125%` AND `> expected + 30 s` (plus absolute `+90 s` ceiling).
    public static func bestOfficialAudioForVideo(
        _ candidates: [Song],
        _ target: Target,
        candidateCanonicals: [String: CanonicalTrackInfo] = [:]
    ) -> Song? {
        // Hard-blocked TV/variety/cover/amateur/DJ sources never convert.
        guard !Song.isHardNonStudioBlock(title: target.title, artist: target.artist) else { return nil }
        let targetTags = Song.recordingVersionTags(title: target.title, artist: target.artist)
        guard !targetTags.contains(.cover) else { return nil }

        var wantedVariants = [parseTitle(target.title, artist: target.artist)]
        if let altTitle = target.alternateTitle, altTitle.nonBlank != nil {
            wantedVariants.append(parseTitle(altTitle, artist: target.alternateArtist ?? target.artist))
        }
        wantedVariants = wantedVariants.filter { !$0.core.isEmpty }
        guard !wantedVariants.isEmpty else { return nil }
        let isTaggedVersion = !targetTags.isEmpty

        let scored: [(Song, Int)] = candidates.compactMap { candidate in
            guard !candidate.isVideo else { return nil }
            if let targetId = target.videoId, !targetId.isEmpty, candidate.videoId == targetId { return nil }
            guard !Song.isHardNonStudioBlock(title: candidate.title, artist: candidate.artist) else { return nil }
            // Reject disguised video uploads carrying an i.ytimg.com video frame and no album link.
            if candidate.albumId == nil, Artwork.isYouTubeVideoThumbnail(candidate.thumbnailUrl) {
                return nil
            }

            let candidateTags = Song.recordingVersionTags(title: candidate.title, artist: candidate.artist)
            guard !candidateTags.contains(.cover) else { return nil }
            // Strict version-tag parity: studio <-> studio, live <-> official live album, etc.
            guard candidateTags == targetTags else { return nil }
            // Live / Instrumental / Acoustic / Remix MVs must match an official album release.
            if isTaggedVersion, candidate.albumId == nil { return nil }

            let candCanonical = candidateCanonicals[candidate.videoId]
            var gotVariants = [parseTitle(candidate.title, artist: candidate.artist)]
            if let altCandTitle = candCanonical?.title, altCandTitle.nonBlank != nil {
                gotVariants.append(parseTitle(altCandTitle, artist: candCanonical?.artist ?? candidate.artist))
            }
            guard let matchedPair = firstMatchingTitlePair(wantedVariants, gotVariants, isTaggedVersion: isTaggedVersion) else {
                return nil
            }
            _ = matchedPair

            // Strict FULL artist lineup verification:
            // Priority 1: YouTube Music artist `browseId` (`artistId` / `artistIds`) identity match
            //   (solves cross-language "Mariah Carey" <-> "瑪麗亞凱莉" with zero false positives).
            // Priority 2: Strict normalized text match across original & canonical (`hl=en`) names.
            guard let artistPoints = strictOfficialArtistScore(
                target,
                candidate: candidate,
                candidateAlternateArtist: candCanonical?.artist
            ) else { return nil }

            // Bidirectional duration sanity guard:
            // - Reject missing runtime or < 45 s
            // - Reject < 65% of original duration (eliminates 2:30 -> 0:16)
            // - Reject > 125% AND > expected + 30 s (and hard > expected + 90 s cap)
            let candSec = secondsOf(candidate.durationText) ?? candCanonical?.durationSeconds
            guard let candSec, candSec >= 45 else { return nil }
            var durationScorePoints = 0
            if let expected = target.durationSec, expected > 0 {
                let minAllowed = max(45.0, Double(expected) * 0.65)
                guard Double(candSec) >= minAllowed else { return nil }
                if Double(candSec) > Double(expected) * 1.25 && candSec > expected + 30 {
                    return nil
                }
                if candSec > expected + 90 {
                    return nil
                }
                durationScorePoints = -abs(expected - candSec)
            }

            let albumBonus = candidate.albumId != nil ? 500 : 0
            let squareGoogleBonus = (candidate.thumbnailUrl?.lowercased().contains("googleusercontent.com") == true) ? 200 : 0
            return (candidate, artistPoints * 1_000 + albumBonus + squareGoogleBonus + durationScorePoints)
        }
        return stableSortedDescending(scored).first?.0
    }

    private static func firstMatchingTitlePair(
        _ wanted: [TitleParts],
        _ got: [TitleParts],
        isTaggedVersion: Bool
    ) -> (TitleParts, TitleParts)? {
        for w in wanted {
            for g in got {
                guard !g.core.isEmpty, w.core == g.core else { continue }
                if !isTaggedVersion, (!w.versions.isEmpty || !g.versions.isEmpty) { continue }
                return (w, g)
            }
        }
        return nil
    }

    /// Every candidate that really is `target`, most confident first. The whole list rather than
    /// the winner: which copy to open is a quality question, and that belongs to
    /// ``SourceResolver``.
    public static func ranked(_ candidates: [Song], _ target: Target) -> [Song] {
        let scored: [(Song, Int)] = candidates.compactMap { candidate in
            score(candidate, target).map { (candidate, $0) }
        }
        // A runtime-identical cover is only a last-resort explanation for catalogues crediting the
        // same master differently. If the search also returned anything carrying the requested
        // artist (localized or canonical English), the different-artist rows leave contention —
        // which also avoids opening their stream URLs while a correct result waits.
        let credited = scored.filter { bestArtistScore(target, $0.0.artist) != nil }
        return stableSortedDescending(credited.isEmpty ? scored : credited).map(\.0)
    }

    /// How confident this is the same recording, or nil when it is not one. Nil is the common and
    /// safe answer: it costs a source its turn, and YouTube still plays what was asked for.
    public static func score(_ candidate: Song, _ target: Target) -> Int? {
        guard !hasDisallowedModification(candidate: candidate, target: target) else { return nil }
        let got = parseTitle(candidate.title, artist: candidate.artist)
        guard !got.core.isEmpty else { return nil }

        var titleVariants = [parseTitle(target.title, artist: target.artist)]
        if let altTitle = target.alternateTitle, altTitle.nonBlank != nil {
            titleVariants.append(parseTitle(altTitle, artist: target.alternateArtist ?? target.artist))
        }
        // Match against either the localized display title or the canonical English title.
        guard let wanted = titleVariants.first(where: { !$0.core.isEmpty && $0.core == got.core && $0.versions == got.versions }) else {
            return nil
        }

        let creditedArtist = bestArtistScore(target, candidate.artist)
        let standardStudio = creditedArtist != nil && wanted.versions.isEmpty && got.versions.isEmpty
        // A music video may carry a long visual intro. That drift is credible only when the row
        // names the same artist; duration must never make an unrelated artist into the song.
        // High-confidence studio matches (non-Live/Remix/Extended) allow up to 3.5 s tight drift
        // so YouTube Official Audio trailing silence never costs a lossless master.
        let gotDurationSec = secondsOf(candidate.durationText)
        let duration: Int
        if gotDurationSec == nil && creditedArtist != nil && target.durationSec != nil && !isKnownLossyQuality(candidate) {
            // Addon omitted runtime (`duration == nil` or `0`), yet this is an exact-title,
            // verified-artist, non-modified non-lossy track: award full duration parity so a
            // duration-bearing lossy/packaging row never outranks the official lossless master.
            duration = durationTight
        } else if let scoredDuration = durationScore(
            target.durationSec,
            gotDurationSec,
            allowVideoDrift: creditedArtist != nil,
            tightLimit: standardStudio ? Self.losslessTightDriftSec : Double(durationTightSec)
        ) {
            duration = scoredDuration
        } else {
            return nil
        }

        let artist: Int
        if let creditedArtist {
            artist = creditedArtist
        } else if !target.isVideo, withinSeconds(candidate, target, creditOverrideSec) {
            // The credits name different people, sometimes because they describe the same
            // recording from different ends: YouTube Music may file a film song under the composer
            // who wrote it, and every store under the singer. A runtime agreeing to the second is
            // the same master; a cover or remix essentially never lands there. Only an exact
            // runtime may stand in, and never a music video's (a 3:30 track by one artist would
            // otherwise pass for another artist's 3:31 video of the same title).
            artist = creditsDisagree
        } else {
            return nil
        }
        let explicit = explicitScore(target: target, candidate: candidate)
        let qualityBonus = isLosslessQualityCandidate(candidate) ? losslessCandidateBonus : 0
        let cleanTitlePoints = isPureCleanTitle(candidate.title) ? cleanTitleBonus : 0
        return base + artist + duration + albumScore(target.album, candidate.albumName) + explicit
            + contextScore(wanted, got) + qualityBonus + cleanTitlePoints
    }

    /// Best artist score across both the display artist and any canonical (`hl=en`) alternate artist.
    private static func bestArtistScore(_ target: Target, _ got: String) -> Int? {
        let primary = artistScore(target.artist, got)
        guard let alt = target.alternateArtist, alt.nonBlank != nil else { return primary }
        let alternate = artistScore(alt, got)
        switch (primary, alternate) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }

    /// Whether otherwise valid rows describe more than one release while the requested track gives
    /// no release to choose between them. JioSaavn has catalogue collisions where title and artist
    /// agree and the audio doesn't, and a different recording can be a second nearer in runtime.
    public static func hasConflictingAlbums(_ candidates: [Song], _ target: Target) -> Bool {
        if let album = target.album, album.nonBlank != nil { return false }
        let comparable = target.durationSec != nil
            ? candidates.filter { withinSeconds($0, target, durationLimitSec) }
            : candidates
        // No catalogue audio within the normal song window: an unlabelled music video with a long
        // intro. Release disagreement can't be resolved from that runtime and must not veto the
        // search's top same-artist result.
        if target.durationSec != nil, comparable.isEmpty { return false }
        return Set(comparable.compactMap { albumKey($0.albumName) }).count > 1
    }

    /// Resolves a JioSaavn release collision only when one close candidate is plainly more fully
    /// credited than every other (a film's original release names the whole vocal ensemble;
    /// compilations cut it down). A tie is not enough to guess on.
    public static func uniquelyMostCreditedCloseMatch(_ candidates: [Song], _ target: Target) -> Song? {
        let close = candidates.filter { withinSeconds($0, target, durationLimitSec) }
        guard close.count >= 2 else { return nil }
        let counted = close.map { ($0, artistNames($0.artist).count) }
        guard let top = counted.map(\.1).max(), top >= 2 else { return nil }
        let winners = counted.filter { $0.1 == top }
        return winners.count == 1 ? winners[0].0 : nil
    }

    /// Whether `candidate` states a runtime within `seconds` of `target`'s. Both halves are
    /// requirements: an unstated runtime is not a near miss, it is a candidate that can't be checked.
    public static func withinSeconds(_ candidate: Song, _ target: Target, _ seconds: Int) -> Bool {
        withinSeconds(candidate, target, Double(seconds))
    }

    /// Fractional-second variant of ``withinSeconds(_:_:_:)`` (used for the 3.5 s studio master
    /// tolerance when title & artist strongly match).
    public static func withinSeconds(_ candidate: Song, _ target: Target, _ seconds: Double) -> Bool {
        guard let wanted = target.durationSec, let got = secondsOf(candidate.durationText) else { return false }
        return Double(abs(wanted - got)) <= seconds
    }

    /// True when a candidate explicitly advertises lossless, Hi-Res, or Dolby Atmos quality.
    public static func isLosslessQualityCandidate(_ candidate: Song) -> Bool {
        switch candidate.sourceQuality {
        case .hiRes, .lossless, .dolby:
            return true
        default:
            return false
        }
    }

    /// True when a candidate explicitly advertises lossy quality (`.high` / `.low` AAC/MP3).
    /// Returns `false` for `.hiRes`, `.lossless`, `.dolby`, and `nil` (unmarked rows whose true
    /// codec is revealed by `/stream`).
    public static func isKnownLossyQuality(_ candidate: Song) -> Bool {
        switch candidate.sourceQuality {
        case .high, .low:
            return true
        default:
            return false
        }
    }

    /// True when the title has no parenthetical or bracketed suffix packaging (e.g. `Hold My Hand`
    /// rather than `Hold My Hand (Official Audio)` or `Hold My Hand [Lyric Video]`).
    public static func isPureCleanTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("(") || trimmed.contains("[") || trimmed.contains("（") || trimmed.contains("【") {
            return false
        }
        return !dash.contains(in: trimmed)
    }

    /// True when a candidate omits runtime (`durationText == nil` or `"0:00"`), yet satisfies high-
    /// confidence official lossless identity: non-lossy (`FLAC`/Hi-Res/Dolby or unmarked `nil` on
    /// a lossless-capable addon — never `.high`/`.low` lossy) + exact normalized title + verified
    /// artist match + zero disallowed modification/packaging tags (Remix / Cover / Lyric Video /
    /// Official Audio / Official Video / etc.).
    public static func isVerifiedDurationlessLosslessMatch(_ candidate: Song, _ target: Target) -> Bool {
        guard secondsOf(candidate.durationText) == nil else { return false }
        guard !isKnownLossyQuality(candidate) else { return false }
        guard !hasDisallowedModification(candidate: candidate, target: target) else { return false }
        let got = parseTitle(candidate.title, artist: candidate.artist)
        guard !got.core.isEmpty else { return false }
        var targetVariants = [parseTitle(target.title, artist: target.artist)]
        if let alt = target.alternateTitle, alt.nonBlank != nil {
            targetVariants.append(parseTitle(alt, artist: target.alternateArtist ?? target.artist))
        }
        guard targetVariants.contains(where: { !$0.core.isEmpty && $0.core == got.core && $0.versions == got.versions }) else {
            return false
        }
        return bestArtistScore(target, candidate.artist) != nil
    }

    /// Strict non-remix / non-cover / non-unofficial filter for lossless addon candidates.
    ///
    /// Rejects any candidate whose title carries modification or non-studio markers (`Remix`,
    /// `Nightcore`, `Cover`, `Guitar`, `Acoustic`, `Live`, `Tribute`, `Slowed`, `Sped Up`,
    /// `Instrumental`, `Karaoke`, `8D`, `Tłumaczenie`, `Official Video`) unless the target's own
    /// title already carries that same marker — and rejects candidates whose artist credit injects
    /// fan-edit/cover/tribute/karaoke tokens absent from the target.
    public static func hasDisallowedModification(candidate: Song, target: Target) -> Bool {
        hasDisallowedModification(
            candidateTitle: candidate.title,
            candidateArtist: candidate.artist,
            targetTitle: target.title,
            targetArtist: target.artist,
            targetAlternateTitle: target.alternateTitle
        )
    }

    public static func hasDisallowedModification(
        candidateTitle: String,
        candidateArtist: String,
        targetTitle: String,
        targetArtist: String,
        targetAlternateTitle: String? = nil
    ) -> Bool {
        let candTitleTokens = foldedAlnumTokens(candidateTitle)
        let candTitleMarkers = modificationMarkers(in: candTitleTokens)
        if !candTitleMarkers.isEmpty {
            let orderedTargetPrimary = modificationMarkers(in: foldedAlnumTokens(targetTitle))
            let orderedTargetAlt = targetAlternateTitle.map { modificationMarkers(in: foldedAlnumTokens($0)) } ?? []
            let allowed = orderedTargetPrimary.union(orderedTargetAlt)
            if !candTitleMarkers.subtracting(allowed).isEmpty {
                return true
            }
        }

        let candArtistTokens = foldedAlnumTokens(candidateArtist)
        let candArtistMarkers = artistModificationMarkers(in: candArtistTokens)
        if !candArtistMarkers.isEmpty {
            let allowedArtist = artistModificationMarkers(in: foldedAlnumTokens(targetArtist))
                .union(artistModificationMarkers(in: foldedAlnumTokens(targetTitle)))
                .union(targetAlternateTitle.map { artistModificationMarkers(in: foldedAlnumTokens($0)) } ?? [])
            if !candArtistMarkers.subtracting(allowedArtist).isEmpty {
                return true
            }
        }
        return false
    }

    /// Returns candidates eligible for the background cover-visual similarity fast-track:
    /// exact normalized title match, passes strict non-remix/non-cover filtering, compatible version
    /// markers, duration within `maxDurationDriftSec` (5 s) when both runtimes are known (candidates
    /// without a stated runtime are kept, not hard-rejected), and a non-empty `thumbnailUrl`.
    public static func visualMatchCandidates(
        _ candidates: [Song],
        target: Target,
        maxDurationDriftSec: Int = 5
    ) -> [Song] {
        var targetVariants = [parseTitle(target.title, artist: target.artist)]
        if let alt = target.alternateTitle, alt.nonBlank != nil {
            targetVariants.append(parseTitle(alt, artist: target.alternateArtist ?? target.artist))
        }
        targetVariants = targetVariants.filter { !$0.core.isEmpty }
        guard !targetVariants.isEmpty else { return [] }

        var eligible: [(song: Song, drift: Int)] = []
        for candidate in candidates {
            guard candidate.thumbnailUrl?.nonBlank != nil else { continue }
            guard !hasDisallowedModification(candidate: candidate, target: target) else { continue }
            let got = parseTitle(candidate.title, artist: candidate.artist)
            guard !got.core.isEmpty else { continue }
            guard targetVariants.contains(where: { $0.core == got.core && $0.versions == got.versions }) else {
                continue
            }
            if let wanted = target.durationSec, let gotSec = secondsOf(candidate.durationText) {
                let drift = abs(wanted - gotSec)
                guard drift <= maxDurationDriftSec else { continue }
                eligible.append((candidate, drift))
            } else {
                // Addon omitted runtime: keep eligible for visual cover verification, ranked after
                // duration-confirmed rows.
                eligible.append((candidate, maxDurationDriftSec + 10))
            }
        }
        return eligible.enumerated()
            .sorted { lhs, rhs in
                let lhsLossless = isLosslessQualityCandidate(lhs.element.song)
                let rhsLossless = isLosslessQualityCandidate(rhs.element.song)
                if lhsLossless != rhsLossless { return lhsLossless }
                let lhsClean = isPureCleanTitle(lhs.element.song.title)
                let rhsClean = isPureCleanTitle(rhs.element.song.title)
                if lhsClean != rhsClean { return lhsClean }
                if lhs.element.drift != rhs.element.drift { return lhs.element.drift < rhs.element.drift }
                return lhs.offset < rhs.offset
            }
            .map(\.element.song)
    }

    private static let singleWordModMarkers: [String: String] = [
        "remix": "remix", "remixes": "remix", "rmx": "remix",
        "nightcore": "nightcore",
        "cover": "cover", "covers": "cover",
        "guitar": "guitar",
        "acoustic": "acoustic",
        "live": "live",
        "tribute": "tribute",
        "slowed": "slowed",
        "spedup": "sped_up",
        "instrumental": "instrumental",
        "karaoke": "karaoke",
        "8d": "8d",
        "tlumaczenie": "tlumaczenie",
    ]

    private static let singleWordArtistModMarkers: [String: String] = [
        "remix": "remix", "remixes": "remix", "rmx": "remix",
        "nightcore": "nightcore",
        "cover": "cover", "covers": "cover",
        "guitar": "guitar",
        "tribute": "tribute",
        "slowed": "slowed",
        "spedup": "sped_up",
        "instrumental": "instrumental",
        "karaoke": "karaoke",
        "8d": "8d",
        "tlumaczenie": "tlumaczenie",
    ]

    private static func foldedAlnumTokens(_ raw: String) -> [String] {
        // Polish `ł`/`Ł` does not decompose under Unicode NFD `.diacriticInsensitive`, so fold it
        // explicitly before folding accents (e.g. `Tłumaczenie` -> `tlumaczenie`).
        let prefolded = raw
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "Ł", with: "l")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var tokens: [String] = []
        var current = ""
        for scalar in prefolded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func modificationMarkers(in tokens: [String]) -> Set<String> {
        var found = Set<String>()
        for (idx, token) in tokens.enumerated() {
            if let canonical = singleWordModMarkers[token] {
                found.insert(canonical)
            }
            if idx + 1 < tokens.count {
                let next = tokens[idx + 1]
                if (token == "sped" || token == "speed") && next == "up" {
                    found.insert("sped_up")
                } else if token == "official" && (next == "video" || next == "mv") {
                    found.insert("official_video")
                } else if token == "official" && next == "audio" {
                    found.insert("official_audio")
                } else if (token == "lyric" || token == "lyrics") && next == "video" {
                    found.insert("lyric_video")
                }
            }
            if idx + 2 < tokens.count {
                if token == "official" && tokens[idx + 1] == "music" && tokens[idx + 2] == "video" {
                    found.insert("official_video")
                } else if token == "official" && tokens[idx + 1] == "m" && tokens[idx + 2] == "v" {
                    found.insert("official_video")
                } else if token == "official" && (tokens[idx + 1] == "lyric" || tokens[idx + 1] == "lyrics") && tokens[idx + 2] == "video" {
                    found.insert("lyric_video")
                }
            }
        }
        return found
    }

    private static func artistModificationMarkers(in tokens: [String]) -> Set<String> {
        var found = Set<String>()
        for (idx, token) in tokens.enumerated() {
            if let canonical = singleWordArtistModMarkers[token] {
                found.insert(canonical)
            }
            if idx + 1 < tokens.count, (token == "sped" || token == "speed") && tokens[idx + 1] == "up" {
                found.insert("sped_up")
            }
        }
        return found
    }

    /// Whether `candidate` and `target` are a high-confidence match on a standard studio recording
    /// (shared artist + matching core title, with neither carrying Live / Remix / Extended version
    /// markers). Such matches qualify for the relaxed 3.5 s duration tolerance.
    public static func isStandardStudioMatch(_ candidate: Song, _ target: Target) -> Bool {
        let got = parseTitle(candidate.title, artist: candidate.artist)
        guard !got.core.isEmpty, got.versions.isEmpty else { return false }
        var variants = [parseTitle(target.title, artist: target.artist)]
        if let altTitle = target.alternateTitle, altTitle.nonBlank != nil {
            variants.append(parseTitle(altTitle, artist: target.alternateArtist ?? target.artist))
        }
        guard variants.contains(where: { !$0.core.isEmpty && $0.core == got.core && $0.versions.isEmpty }) else {
            return false
        }
        return bestArtistScore(target, candidate.artist) != nil
    }

    /// Effective Explicit/Clean edition of a candidate row: inspects explicit title/album markers
    /// such as `(Clean)` / `(Edited)` / `(Explicit)` first, then falls back to `candidate.isExplicit`.
    public static func effectiveCandidateExplicit(_ candidate: Song) -> Bool? {
        let combined = [candidate.title, candidate.albumName ?? ""].joined(separator: " ")
        if cleanEditionMarker.contains(in: combined) { return false }
        if explicitEditionMarker.contains(in: combined) { return true }
        return candidate.isExplicit
    }

    /// Resolves the desired explicit flag (`true` = Explicit, `false` = Clean) and whether it
    /// originated from an authoritative source cue (`[E]` badge, Clean album page, or `(Clean)` /
    /// `(Edited)` title/album marker) versus the user's Settings -> Audio Quality preference.
    public static func desiredExplicit(for target: Target) -> (wanted: Bool, strongSourceCue: Bool) {
        let combined = [target.title, target.alternateTitle ?? "", target.album ?? ""].joined(separator: " ")
        if target.isExplicit == true || explicitEditionMarker.contains(in: combined) {
            return (true, true)
        }
        if cleanEditionMarker.contains(in: combined) || target.isExplicit == false {
            return (false, true)
        }
        return (target.editionPreference.prefersExplicit, false)
    }

    /// Yes/no, for the YouTube seed lookup behind autoplay and for tests.
    public static func matches(_ candidate: Song, title: String, artist: String, durationSec: Int? = nil) -> Bool {
        score(candidate, Target(title, artist, durationSec: durationSec)) != nil
    }

    /// Whether two runtimes differ by more than ``durationLimitSec`` — a cached or live stream that
    /// is a different edit from the requested catalogue track.
    public static func isSevereMismatch(expectedSec: Int?, actualSec: Int?) -> Bool {
        guard let expectedSec, let actualSec else { return false }
        return abs(actualSec - expectedSec) > durationLimitSec
    }

    // MARK: Title

    struct TitleParts: Hashable {
        /// The title proper, lowercased, one entry per word.
        var words: [String]
        /// `words` with everything but letters and digits removed — what identity is compared on.
        var core: String
        /// Markers meaning a different take: `remix`, `live`, `acoustic`. Sorted, like Kotlin's
        /// `sortedSetOf`, so the searchable title lists them in a stable order.
        var versions: [String]
        /// Words dropped with the packaging. A tie-break hint, never a veto.
        var context: Set<String>
    }

    static func parseTitle(_ raw: String, artist: String = "") -> TitleParts {
        var versions = Set<String>()
        var context = Set<String>()
        var text = raw.lowercased().replacingOccurrences(of: "&", with: " and ")

        // Bracketed asides, innermost first: `(From "Satyamev Jayate")`, `[Official Audio]`.
        for _ in 0..<bracketPasses {
            let matches = bracketed.matches(in: text)
            if matches.isEmpty { break }
            var rebuilt = ""
            var cursor = text.startIndex
            for match in matches {
                guard let whole = Range(match.range, in: text), let inner = Range(match.range(at: 1), in: text) else { continue }
                rebuilt += text[cursor..<whole.lowerBound]
                classify(String(text[inner]), &versions, &context)
                rebuilt += " "
                cursor = whole.upperBound
            }
            rebuilt += text[cursor...]
            text = rebuilt
        }
        // An unbalanced bracket — a title truncated mid-aside — takes the rest of the line with it.
        if let open = text.firstIndex(where: { $0 == "(" || $0 == "[" || $0 == "（" || $0 == "【" }) {
            classify(String(text[open...]), &versions, &context)
            text = String(text[..<open])
        }

        // Dash- and pipe-separated tails: "Paniyon Sa - Satyamev Jayate", "Song | Official Video".
        // The "Artist - Title" upload convention inverts it, so a head that is just the artist's
        // name hands over to the tail.
        for _ in 0..<dashPasses {
            guard let match = dash.firstMatch(in: text), let range = Range(match.range, in: text) else { break }
            let head = String(text[..<range.lowerBound])
            let tail = String(text[range.upperBound...])
            if isArtistName(head, artist) {
                classify(head, &versions, &context)
                text = tail
            } else {
                classify(tail, &versions, &context)
                text = head
            }
        }

        // A feat. credit belongs to the artist field wherever a catalogue prints it.
        text = featuring.replacing(in: text, with: " ")

        // Strip unbracketed YouTube MV / lyric-video packaging phrases ("Official Music Video",
        // "Official MV", "Lyrics Video", "官方完整版", "動態歌詞", etc.), keeping the original text
        // if stripping would leave the title empty.
        let strippedMV = mvNoise.replacing(in: text, with: " ")
        if !wordSplit.split(strippedMV).map({ nonAlnum.replacing(in: $0, with: "") }).filter({ !$0.isEmpty }).isEmpty {
            text = strippedMV
        }

        var words = wordSplit.split(text)
            .map { nonAlnum.replacing(in: $0, with: "") }
            .filter { !$0.isEmpty && !joiningWords.contains($0) }
        // "Paniyon Sa Full Song", "Tum Hi Ho Audio": an unbracketed trailing label. Never stripped
        // to nothing — a track really called "Song" keeps its name.
        while words.count > 1, let last = words.last, trailingNoise.contains(normalizeScript(last)) {
            words.removeLast()
        }
        return TitleParts(
            words: words,
            core: normalizeScript(words.joined()),
            versions: versions.sorted(),
            context: context
        )
    }

    /// Files one dropped segment under versions or context. A segment naming a take is identity;
    /// everything else is packaging. `Album Version`, `Radio Edit` and friends read like takes and
    /// describe the ordinary release.
    private static func classify(_ segment: String, _ versions: inout Set<String>, _ context: inout Set<String>) {
        let cleaned = mvNoise.replacing(in: segment, with: " ")
        let words = wordSplit.split(cleaned)
            .map { nonAlnum.replacing(in: $0, with: "") }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return }
        let normalizedWords = words.map(normalizeScript)
        if neutralSegments.contains(normalizedWords.joined()) { return }
        let marks = normalizedWords.filter { versionWords.contains($0) }
        if !marks.isEmpty {
            versions.formUnion(marks)
            return
        }
        context.formUnion(normalizedWords.filter { $0.count > 2 && !noiseWords.contains($0) })
    }

    /// Whether `text` is nothing but (part of) `artist` — the "Artist - Title" upload shape.
    private static func isArtistName(_ text: String, _ artist: String) -> Bool {
        guard artist.nonBlank != nil else { return false }
        let words = wordSplit.split(normalizeScript(text))
            .map { nonAlnum.replacing(in: $0, with: "") }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return false }
        let credited = Set(
            wordSplit.split(normalizeScript(artist.lowercased()))
                .map { nonAlnum.replacing(in: $0, with: "") }
                .filter { !$0.isEmpty }
        )
        return words.allSatisfy { credited.contains($0) }
    }

    // MARK: Artist

    /// Points for the credit agreeing, nil when it disagrees. A partial credit must survive — a
    /// duet's "Atif Aslam" and "Atif Aslam, Tulsi Kumar" are one recording — and a side with no
    /// credit at all scores zero: there is nothing to disagree with.
    private static func artistScore(_ wanted: String, _ got: String) -> Int? {
        let want = artistNames(wanted)
        let have = artistNames(got)
        if want.isEmpty || have.isEmpty { return 0 }
        guard sharesArtist(wanted, got) else { return nil }
        return want == have ? artistExact : artistShared
    }

    /// The credited artists, each as its own list of words, so containment is checked on whole
    /// names ("Queen" is not one of "Queensrÿche"'s artists). Single ASCII letters go: "A. R. Rahman"
    /// is "AR Rahman", while non-ASCII (CJK/Kana/Hangul) tokens are preserved regardless of length.
    static func artistNames(_ value: String) -> Set<[String]> {
        Set(
            artistSeparators.split(normalizeScript(value.lowercased()))
                .map { name in
                    wordSplit.split(name)
                        .map { nonAlnum.replacing(in: $0, with: "") }
                        .filter { !$0.isEmpty && ($0.count > 1 || $0.unicodeScalars.contains { !$0.isASCII }) }
                }
                .filter { !$0.isEmpty }
        )
    }

    private static let disqualifyingArtistTokens: Set<String> = [
        "dj", "remix", "remixes", "rmx", "cover", "covers", "tribute", "karaoke",
        "instrumental", "backing", "nightcore", "lofi", "8d", "lullaby", "kids",
        "chipmunks", "musicbox", "parody", "synthesia"
    ]

    private static func sameArtist(_ a: [String], _ b: [String]) -> Bool {
        // Never treat "Wham!" as matching "DJ Wham Bam" or "Wham Tribute Band" when one side adds
        // a DJ / cover / remix / tribute / karaoke modifier absent from the other side.
        let aBad = Set(a).intersection(disqualifyingArtistTokens)
        let bBad = Set(b).intersection(disqualifyingArtistTokens)
        if aBad != bBad { return false }
        return runOf(a, b) || runOf(b, a)
    }

    /// Strict FULL artist lineup verification for MV -> Official Album Audio conversion:
    /// - **Priority 1 (Cross-language `browseId` identity)**: compares YouTube Music Artist Channel
    ///   IDs (`artistId` / `artistIds`) first so localized names like `Mariah Carey` <-> `瑪麗亞凱莉`
    ///   verify at 100% confidence when they share the exact same channel/artist `browseId`, while
    ///   still requiring full lineup coverage on multi-artist duets (`蔡依林 X 韋禮安`).
    /// - **Priority 2 (Normalized exact text)**: extracts ALL credited artists from `target.artist`
    ///   (including `X` / `×` / `&` / `,` / `、` duets) plus featured artists inside `target.title`,
    ///   and requires EVERY required artist to exact-match across localized or `hl=en` canonical
    ///   artist names (never substring-matching `"Wham!"` -> `"DJ Wham Bam"`).
    /// - Always rejects any added disqualifying DJ/cover/tribute/karaoke artist tokens.
    private static func strictOfficialArtistScore(
        _ target: Target,
        candidate: Song,
        candidateAlternateArtist: String? = nil
    ) -> Int? {
        var wantedVariants = [target.artist]
        if let alt = target.alternateArtist, alt.nonBlank != nil {
            wantedVariants.append(alt)
        }
        var gotVariants = [candidate.artist]
        if let altCand = candidateAlternateArtist, altCand.nonBlank != nil {
            gotVariants.append(altCand)
        }
        let parsedGotVariants = gotVariants
            .map { normalizedArtistList($0, stripYouTubeChannelSuffix: false) }
            .filter { !$0.isEmpty }
        guard !parsedGotVariants.isEmpty else { return nil }

        let titleFeatured = featuredArtistsFromTitle(target.title)

        // Reject if candidate artist carries any disqualifying DJ/cover/tribute/karaoke token.
        let gotAllTokens = Set(parsedGotVariants.flatMap { $0.flatMap { $0 } })
        let wantedAllTokens = Set(
            (wantedVariants.flatMap { normalizedArtistList($0, stripYouTubeChannelSuffix: true) } + titleFeatured)
                .flatMap { $0 }
        )
        if !gotAllTokens.intersection(disqualifyingArtistTokens).subtracting(wantedAllTokens).isEmpty {
            return nil
        }

        // Priority 1: YouTube Music Artist `browseId` exact identity match.
        let targetIds = normalizedArtistBrowseIds(primary: target.artistId, all: target.artistIds)
        let candidateIds = normalizedArtistBrowseIds(primary: candidate.artistId, all: candidate.artistIds ?? [])
        if !targetIds.isEmpty, !candidateIds.isEmpty {
            let maxWantedCount = wantedVariants
                .map { raw -> Int in
                    var list = normalizedArtistList(raw, stripYouTubeChannelSuffix: true)
                    for feat in titleFeatured where !list.contains(where: { exactArtistTokensMatch($0, feat) }) {
                        list.append(feat)
                    }
                    return list.count
                }
                .max() ?? 1
            if maxWantedCount <= 1 {
                // Solo track: matching channel/artist `browseId` guarantees 100% same artist across
                // any language (e.g. `Mariah Carey` <-> `瑪麗亞凱莉`).
                if !targetIds.isDisjoint(with: candidateIds) {
                    return artistExact + 5
                }
            } else if targetIds.count >= maxWantedCount && targetIds.isSubset(of: candidateIds) {
                // Multi-artist track where ALL required singers carry verified matching `browseId`s.
                return artistExact + 5
            }
        }

        // Priority 2: Strict exact full-lineup text matching across original & `hl=en` names.
        var bestScore: Int?
        for wantedRaw in wantedVariants {
            var wantList = normalizedArtistList(wantedRaw, stripYouTubeChannelSuffix: true)
            for feat in titleFeatured where !wantList.contains(where: { exactArtistTokensMatch($0, feat) }) {
                wantList.append(feat)
            }
            guard !wantList.isEmpty else { continue }

            for gotList in parsedGotVariants {
                // EVERY credited artist in `wantList` must exact-match an artist in `gotList`.
                let allWantedPresent = wantList.allSatisfy { wantedArtist in
                    gotList.contains { exactArtistTokensMatch(wantedArtist, $0) }
                }
                guard allWantedPresent else { continue }

                let exactLineup = wantList.count == gotList.count
                    && gotList.allSatisfy { gotArtist in wantList.contains { exactArtistTokensMatch(gotArtist, $0) } }
                let primaryExact = exactArtistTokensMatch(wantList[0], gotList[0])
                let points = exactLineup ? artistExact : (primaryExact ? 18 : artistShared)
                bestScore = max(bestScore ?? 0, points)
            }
        }
        return bestScore
    }

    private static func normalizedArtistBrowseIds(primary: String?, all: [String]) -> Set<String> {
        var ids = Set<String>()
        if let primary {
            let trimmed = primary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { ids.insert(trimmed) }
        }
        for id in all {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { ids.insert(trimmed) }
        }
        return ids
    }

    /// Extracts featured artists credited inside parentheses or after `feat.`/`ft.`/`合作演出` in a
    /// title (e.g. `Song (feat. Swae Lee)` or `Song (合作演出：韋禮安)`).
    private static func featuredArtistsFromTitle(_ title: String) -> [[String]] {
        let lower = title.lowercased()
        let markers = ["feat.", "feat ", "ft.", "ft ", "featuring ", "合作演出：", "合作演出:", "合作演出 "]
        var found: [[String]] = []
        for marker in markers {
            guard let range = lower.range(of: marker) else { continue }
            let tail = title[range.upperBound...]
            let clipped = tail.prefix { !["(", ")", "[", "]", "（", "）", "【", "】", "|", "—", "–"].contains($0) }
            let cleaned = String(clipped).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                for artist in normalizedArtistList(cleaned, stripYouTubeChannelSuffix: false) {
                    if !found.contains(where: { exactArtistTokensMatch($0, artist) }) {
                        found.append(artist)
                    }
                }
            }
        }
        return found
    }

    private static func exactArtistTokensMatch(_ a: [String], _ b: [String]) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return a.joined() == b.joined()
    }

    private static func normalizedArtistList(_ raw: String, stripYouTubeChannelSuffix: Bool) -> [[String]] {
        var cleaned = normalizeScript(raw.lowercased()).trimmingCharacters(in: .whitespacesAndNewlines)
        if stripYouTubeChannelSuffix {
            for suffix in [" - topic", " topic", " official channel", " official"] {
                if cleaned.hasSuffix(suffix) {
                    cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        // Normalize collaboration "×" and "合作演出" into a comma separator before splitting.
        cleaned = cleaned
            .replacingOccurrences(of: "×", with: ",")
            .replacingOccurrences(of: "合作演出：", with: ",")
            .replacingOccurrences(of: "合作演出:", with: ",")
            .replacingOccurrences(of: "合作演出", with: ",")
            .replacingOccurrences(of: "合唱", with: ",")
        return artistSeparators.split(cleaned)
            .map { segment -> [String] in
                var tokens = wordSplit.split(segment)
                    .map { nonAlnum.replacing(in: $0, with: "") }
                    .filter { !$0.isEmpty }
                if stripYouTubeChannelSuffix, let last = tokens.last {
                    if last == "vevo", tokens.count > 1 {
                        tokens.removeLast()
                    } else if last.hasSuffix("vevo"), last.count > 4 {
                        tokens[tokens.count - 1] = String(last.dropLast(4))
                    }
                }
                return tokens.filter { !$0.isEmpty }
            }
            .filter { !$0.isEmpty }
    }

    /// Whether `outer` contains `inner` as a run of whole words.
    private static func runOf(_ outer: [String], _ inner: [String]) -> Bool {
        guard !inner.isEmpty, inner.count <= outer.count else { return false }
        return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
    }

    // MARK: Duration, album, explicit

    /// Points for the runtimes agreeing, nil when too far apart to be the same recording. The
    /// strongest signal there is: it catches the ten-minute loop, the album-side upload, the snippet.
    private static func durationScore(_ wanted: Int?, _ got: Int?, allowVideoDrift: Bool, tightLimit: Double) -> Int? {
        guard let wanted, let got else { return 0 }
        let drift = Double(abs(wanted - got))
        if drift > Double(durationLimitSec), allowVideoDrift, drift <= Double(videoDurationLimitSec) { return 0 }
        if drift > Double(durationLimitSec) { return nil }
        return drift <= tightLimit ? durationTight : durationLoose
    }

    /// Exact release agreement outweighs a tight-versus-loose runtime, so the known album beats a
    /// different release one second closer. Disagreement is not a veto: compilations hold masters.
    private static func albumScore(_ wanted: String?, _ got: String?) -> Int {
        guard let want = albumKey(wanted), let have = albumKey(got) else { return 0 }
        return want == have ? albumExact : 0
    }

    /// Soft-prioritizes the matching Explicit / Clean lossless edition (following authoritative
    /// source cues first, then Settings -> Audio Quality preference) while still allowing a
    /// graceful fallback to the other edition when only one exists on the lossless catalogue.
    private static func explicitScore(target: Target, candidate: Song) -> Int {
        let desired = desiredExplicit(for: target)
        guard let got = effectiveCandidateExplicit(candidate) else { return 0 }
        if got == desired.wanted {
            return desired.strongSourceCue ? explicitExactStrong : explicitExactPreference
        }
        return desired.strongSourceCue ? explicitMismatchStrong : explicitMismatchPreference
    }

    /// Punctuation, spacing and a trailing edition label are formatting, not release identity.
    static func albumKey(_ value: String?) -> String? {
        var text = normalizeScript((value ?? "").lowercased().trimmingCharacters(in: .whitespaces))
        guard !text.isEmpty else { return nil }
        for _ in 0..<bracketPasses { text = bracketed.replacing(in: text, with: " ") }
        let key = wordSplit.split(text)
            .map { nonAlnum.replacing(in: $0, with: "") }
            .filter { !$0.isEmpty && !albumNoiseWords.contains($0) }
            .joined()
        return key.isEmpty ? nil : key
    }

    /// Normalizes Traditional Han characters to Simplified Han so Traditional (`hl=zh-TW`) and
    /// Simplified catalogue metadata match each other, while leaving non-Han scripts untouched.
    private static func normalizeScript(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !$0.isASCII }) else { return text }
        return text.applyingTransform(traditionalToSimplified, reverse: false) ?? text
    }

    /// "3:45" or "1:02:03" as whole seconds; nil for anything else (and for zero).
    public static func secondsOf(_ text: String?) -> Int? {
        guard let parts = text?.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false),
              (2...3).contains(parts.count) else { return nil }
        var total = 0
        for part in parts {
            guard let number = Int(part.trimmingCharacters(in: .whitespaces)) else { return nil }
            total = total * 60 + number
        }
        return total > 0 ? total : nil
    }

    /// "M:SS" for a runtime in seconds, as sources fill in `durationText`.
    static func durationText(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// A nudge when both listings mention the same film or album in their asides.
    private static func contextScore(_ wanted: TitleParts, _ got: TitleParts) -> Int {
        wanted.context.isDisjoint(with: got.context) ? 0 : contextShared
    }

    /// Kotlin's `sortedByDescending`, which is stable: equal scores keep their input order.
    private static func stableSortedDescending(_ scored: [(Song, Int)]) -> [(Song, Int)] {
        scored.enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element)
    }

    // MARK: Weights

    private static let base = 100
    private static let artistExact = 25
    private static let artistShared = 10
    /// A match the runtime vouched for rather than the credit: a penalty, so any properly credited
    /// candidate beats it.
    private static let creditsDisagree = -30
    /// How exactly runtimes must agree to stand in for a shared credit.
    private static let creditOverrideSec = 2
    private static let durationTight = 40
    private static let durationLoose = 15
    private static let albumExact = 35
    private static let explicitExactStrong = 45
    private static let explicitExactPreference = 40
    private static let explicitMismatchStrong = -25
    private static let explicitMismatchPreference = -20
    private static let contextShared = 20
    /// Prefers verified lossless/Hi-Res/Atmos rows over lossy AAC rows on equal matches.
    private static let losslessCandidateBonus = 20
    /// Prefers pure official song titles (e.g. `Hold My Hand`) over bracketed packaging titles
    /// (e.g. `Hold My Hand (Official Audio)`).
    private static let cleanTitleBonus = 18
    /// Within this many seconds is the same master, allowing for trimmed silence.
    private static let durationTightSec = 3
    /// Relaxed tight tolerance (3.5 s) for high-confidence studio matches (non-Live/Remix/Extended)
    /// so YouTube Official Audio trailing silence doesn't cost a lossless album master.
    public static let losslessTightDriftSec: Double = 3.5
    /// Past this, two tracks sharing a title are not sharing a recording.
    public static let durationLimitSec = 30
    /// Visual intros/outros can make a video substantially longer than its audio master.
    private static let videoDurationLimitSec = 90
    private static let bracketPasses = 3
    private static let dashPasses = 3

    private static let traditionalToSimplified = StringTransform(rawValue: "Traditional-Simplified")
    private static let bracketed = Pattern(
        #"[(\[（【]([^()\[\]（）【】]*)[)\]）】]"#,
        fallback: #"[(\[]([^()\[\]]*)[)\]]"#
    )
    private static let dash = Pattern(#"\s+[-–—|]+\s+"#, fallback: #"\s+-\s+"#)
    private static let featuring = Pattern(#"\b(feat|ft|featuring|with)\b.*"#, fallback: #"\bfeat\b.*"#)
    /// Multi-word & CJK YouTube MV / lyric-video / movie-drama theme-song labels stripped from
    /// titles and bracketed asides so addon matching always queries the clean track title.
    private static let mvNoise = Pattern(
        #"(?:\bofficial\s+(?:music\s+video|lyrics?\s+video|m/?v|video|audio|visualizer)(?:\s+version)?\b|\b(?:music\s+video|lyrics?\s+video|m/v)\b|\bfrom\s+the\s+(?:motion\s+picture|film|movie|netflix\s+series|original\s+series)[^()\[\]]*|\boriginal\s+motion\s+picture\s+soundtrack\b|(?:netflix|disney\+?|hbo)?\s*(?:影集|劇集|剧集|電視劇|电视剧|偶像劇|偶像剧|電影|电影|動畫|动画)?\s*《[^》]*》\s*(?:電影|电影|電視劇|电视剧|偶像劇|偶像剧|動畫|动画|影集|劇集|剧集|網路劇|网剧|遊戲|游戏)?\s*(?:中文|華語|华语|國語|国语|全球|官方|電影|电影)?\s*(?:主題曲|主题曲|片尾曲|片頭曲|片头曲|插曲|宣傳曲|宣传曲|推廣曲|推广曲|印象曲|概念曲|原聲帶|原声带)?|(?:電影|电影|電視劇|电视剧|偶像劇|偶像剧|動畫|动画|影集|遊戲|游戏)\s*(?:中文|華語|华语|官方)?\s*(?:主題曲|主题曲|片尾曲|片頭曲|片头曲|插曲|宣傳曲|宣传曲|推廣曲|推广曲|印象曲|原聲帶|原声带)|官方\s*(?:完整版\s*(?:m/?v)?|音樂錄影帶|音乐录影带|高畫質\s*(?:m/?v)?|高清\s*(?:m/?v)?|歌詞版|歌词版|音訊|音频|中字|試聽|试听|m/?v|版)|完整版\s*m/?v|動態歌詞版?|动态歌词版?|歌詞版|歌词版|高畫質版?|高清版?|中文字幕|中日字幕|中韓字幕|韓中字幕|繁中歌詞|字幕版|無損音質|无损音质|高音質|高音质)"#,
        caseInsensitive: true,
        fallback: #"\bofficial\s+(?:music\s+video|mv|video|audio)\b"#
    )
    /// Splits words on ASCII whitespace, Unicode space separators (including full-width U+3000),
    /// periods, and middle dots. Uses ICU `\u3000` (4 hex digits, no braces — `\u{3000}` is invalid
    /// in ICU NSRegularExpression when passed inside a Swift raw string).
    private static let wordSplit = Pattern(#"[\s\u3000\p{Zs}.·・]+"#, fallback: #"[\s.]+"#)
    private static let nonAlnum = Pattern(#"[^\p{L}\p{N}]"#, fallback: #"[^a-zA-Z0-9]"#)
    private static let artistSeparators = Pattern(
        #"\s*(?:[,&/;·|、，／＆・]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#,
        fallback: #"\s*[,&/;·|]\s*"#
    )
    /// Detects Clean / Edited edition markers in titles or album names without throwing.
    private static let cleanEditionMarker = Pattern(
        #"(?:[(\[（【][^)\]）】]*\b(?:clean|edited|censored|radio\s+clean)\b[^)\]）】]*[)\]）】]|\b(?:clean\s+(?:version|edit)|edited\s+version|censored\s+version)\b)"#,
        caseInsensitive: true,
        fallback: #"\bclean\b"#
    )
    /// Detects Explicit / Uncensored edition markers in titles or album names without throwing.
    private static let explicitEditionMarker = Pattern(
        #"(?:[(\[（【][^)\]）】]*\b(?:explicit|uncensored|dirty)\b[^)\]）】]*[)\]）】]|\b(?:explicit\s+(?:version|edit)|uncensored\s+version)\b)"#,
        caseInsensitive: true,
        fallback: #"\bexplicit\b"#
    )

    /// What makes a listing a different recording. On one side only, refused outright.
    private static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley",
        "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke",
        // A stem is not the song: "Vocals Only" carries the right title and artist.
        "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem",
        "cover", "demo", "reprise", "remake", "rework", "extended", "edit",
        "version", "mix", "dub", "vip", "session", "sessions",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic",
        "part", "pt", "chapter",
    ]

    /// Asides that read like a version and describe the ordinary release.
    private static let neutralSegments: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion",
        "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion",
        "explicitedit", "explicit", "uncensored", "uncensoredversion", "dirtyversion",
        "cleanversion", "cleanedit", "clean", "editedversion", "edited", "censoredversion", "censored",
        "deluxeversion", "originaltrack", "officialmusicvideo", "officialmv",
        "officialvideo", "officialvideoversion", "musicvideo", "musicvideoversion",
        "lyricsvideo", "lyricvideo", "officiallyricsvideo", "officiallyricvideo",
        "官方完整版", "官方完整版mv", "官方mv", "官方版", "动态歌词", "动态歌词版", "歌词版",
    ]

    /// Packaging words, worth nothing as a tie-break because everything has them.
    private static let noiseWords: Set<String> = [
        "official", "video", "audio", "lyrics", "lyric", "lyrical", "visualizer",
        "song", "songs", "full", "music", "the", "and", "from", "feat", "ft",
        "featuring", "with", "new", "latest", "free", "download", "remaster",
        "remastered", "explicit", "clean", "edited", "censored", "uncensored",
        "bonus", "track", "deluxe", "original",
        "album", "single", "hd", "hq", "4k", "mp3", "mv", "pv",
        "官方", "完整版", "高画质", "高清", "动态歌词", "歌词版", "字幕版", "无损", "高音质",
    ]

    private static let albumNoiseWords: Set<String> = [
        "album", "deluxe", "edition", "expanded", "remaster", "remastered",
        "version", "explicit", "clean", "edited", "censored", "uncensored", "bonus", "anniversary",
    ]

    /// Trailing labels an upload hangs on a title with no brackets to hold them.
    private static let trailingNoise: Set<String> = [
        "song", "songs", "video", "audio", "lyrics", "lyric", "lyrical", "visualizer",
        "official", "full", "hd", "hq", "4k", "mp3", "mv", "pv", "ost", "soundtrack",
        "官方", "完整版", "高画质", "高清", "动态歌词", "歌词版", "字幕版", "无损", "高音质",
        "主题曲", "片尾曲", "片头曲", "插曲", "宣传曲", "推广曲", "中文主题曲", "电影主题曲",
    ]

    /// Dropped from the core so "Jack and Jill" and "Jack & Jill" are one title.
    private static let joiningWords: Set<String> = ["and"]
}
