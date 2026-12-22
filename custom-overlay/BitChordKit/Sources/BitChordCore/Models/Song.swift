import Foundation

// Ports data/model/Models.kt (Song and its helpers).

/// Canonical (original / English `hl=en`) metadata for a YouTube Music track, used alongside
/// localized (`hl=zh-TW`) display metadata so lossless addons and international lyrics databases
/// match tracks even when the UI displays translated artist or movie-subtitle names.
public struct CanonicalTrackInfo: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var durationSeconds: Int?

    public init(title: String, artist: String, durationSeconds: Int? = nil) {
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
    }
}

/// Tier of an item in the playback queue.
///
/// Raw values are the Android enum names, so persisted queues and backups read the same on both.
public enum QueueTier: String, Codable, Hashable, Sendable, CaseIterable {
    /// Explicitly queued by the user ("Play Next", "Add to Queue", or a preserved user queue).
    case userQueue = "USER_QUEUE"
    /// Part of the active album, playlist or artist collection.
    case context = "CONTEXT"
    /// Radio recommendations appended when the context and user queue run out.
    case autoplay = "AUTOPLAY"
}

/// A queue-level origin shown above Now Playing ("Playing from …"), in the style of Spotify.
public enum PlaybackSourceType: String, Codable, Hashable, Sendable, CaseIterable {
    case home = "HOME"
    case search = "SEARCH"
    case history = "HISTORY"
    case replay = "REPLAY"
    case explore = "EXPLORE"
    case browse = "BROWSE"
    case sharedLink = "SHARED_LINK"
    case queue = "QUEUE"
}

/// What a non-YouTube source says it can serve a recording at.
///
/// Carried on the row rather than discovered at stream time because it is the only thing that
/// distinguishes two catalogues holding the same track, and the choice between them has to be made
/// *before* either is asked for a URL. Without it a Deezer row and a 16-bit FLAC row look identical,
/// the FLAC loses a tie-break on artist spelling, and the track plays as a 128 kbps MP3.
public enum SourceQuality: String, Codable, Hashable, Sendable, CaseIterable {
    case hiRes = "HI_RES"
    case lossless = "LOSSLESS"
    case high = "HIGH"
    case low = "LOW"
    /// The immersive (Dolby Atmos) mix, published by some catalogues as its own row. Not a rung on
    /// the same ladder as the other three: Tidal files these rows under `LOW`, so Sources reads
    /// the row's audio mode rather than its bitrate label (Android `ModuleSource.DOLBY`).
    case dolby = "DOLBY"
}

/// A playable track: a YouTube Music row, a source-backed row, a download or a local file.
///
/// The shared vocabulary of the whole app. It round-trips through JSON (queue persistence,
/// downloads, party sync), and decoding is deliberately lenient: every field except `videoId`,
/// `title` and `artist` may be missing, unknown enum values decode as their default, and unknown
/// keys are ignored — so JSON written by an older or newer build still loads.
public struct Song: Codable, Hashable, Sendable, Identifiable {
    public var videoId: String
    public var title: String
    public var artist: String
    public var thumbnailUrl: String?
    /// Display duration as YouTube sends it (`"3:45"`). See ``durationMillis``.
    public var durationText: String?
    /// Browse ids lifted from the row, used by the long-press actions and cross-language artist matching.
    public var artistId: String?
    /// All artist channel `browseId`s credited on this row (e.g. both singers of a duet), optional
    /// for full backwards compatibility with persisted queues and caches.
    public var artistIds: [String]?
    public var albumId: String?
    /// Names the album page header, which ``albumId`` alone can't.
    public var albumName: String?
    /// A music-video upload rather than the catalogue track.
    public var isVideo: Bool
    /// True for a video upload and for its manually selected catalogue match. The latter stays
    /// video-origin so playback policies such as Automix don't mistake a converted video for a
    /// normal music track. Defaults to ``isVideo``.
    public var isVideoOrigin: Bool
    /// This track's identity *within one playlist*, which is not its ``videoId``: the same song
    /// added twice is two entries with two set-video-ids, and removing one of them is only
    /// expressible in those terms. Present only on rows parsed from a playlist page.
    public var setVideoId: String?
    /// Which queue tier this track belongs to in the playback timeline.
    public var queueTier: QueueTier
    /// Unique, immutable queue-entry identity assigned when the track enters the player's queue.
    /// Preserved across stream transformations and persistence.
    public var queueEntryId: String?
    /// The seed title of an explicitly started radio. Every item in that queue carries the same
    /// value, so the player can keep naming the station across skips and queue edits.
    public var radioName: String?
    /// File URL (as a string) for downloaded or imported audio.
    public var localUri: String?
    /// A premium rendition marker recorded for the Downloads list (for example `"FLAC"`).
    public var downloadFormat: String?
    /// Filesystem path backing ``localUri`` when known.
    public var localPath: String?
    /// Timestamps used only to sort downloaded and imported libraries (seconds since 1970).
    public var localDateAddedSeconds: Int64?
    public var localDateModifiedSeconds: Int64?
    /// What a non-YouTube source says it can serve this recording at; nil for every row that
    /// didn't come from one.
    public var sourceQuality: SourceQuality?
    /// Explicit-content state from the catalogue; nil when that source does not say.
    public var isExplicit: Bool?
    /// The page, collection or feed section that put this track in the queue.
    ///
    /// Deliberately separate from ``albumName``: a song can belong to an album while it was played
    /// from Search, History, a playlist or a shelf. Kept on every queue item so Now Playing can
    /// name the origin after skips and after a restored queue.
    public var playbackSource: String?
    /// Where tapping ``playbackSource`` should return in the app.
    public var playbackSourceType: PlaybackSourceType?
    /// Browse id for an album, playlist or other source page.
    public var playbackSourceId: String?

    public init(
        videoId: String,
        title: String,
        artist: String,
        thumbnailUrl: String? = nil,
        durationText: String? = nil,
        artistId: String? = nil,
        artistIds: [String]? = nil,
        albumId: String? = nil,
        albumName: String? = nil,
        isVideo: Bool = false,
        isVideoOrigin: Bool? = nil,
        setVideoId: String? = nil,
        queueTier: QueueTier = .context,
        queueEntryId: String? = nil,
        radioName: String? = nil,
        localUri: String? = nil,
        downloadFormat: String? = nil,
        localPath: String? = nil,
        localDateAddedSeconds: Int64? = nil,
        localDateModifiedSeconds: Int64? = nil,
        sourceQuality: SourceQuality? = nil,
        isExplicit: Bool? = nil,
        playbackSource: String? = nil,
        playbackSourceType: PlaybackSourceType? = nil,
        playbackSourceId: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailUrl = thumbnailUrl
        self.durationText = durationText
        self.artistId = artistId
        self.artistIds = artistIds
        self.albumId = albumId
        self.albumName = albumName
        self.isVideo = isVideo
        self.isVideoOrigin = isVideoOrigin ?? isVideo
        self.setVideoId = setVideoId
        self.queueTier = queueTier
        self.queueEntryId = queueEntryId
        self.radioName = radioName
        self.localUri = localUri
        self.downloadFormat = downloadFormat
        self.localPath = localPath
        self.localDateAddedSeconds = localDateAddedSeconds
        self.localDateModifiedSeconds = localDateModifiedSeconds
        self.sourceQuality = sourceQuality
        self.isExplicit = isExplicit
        self.playbackSource = playbackSource
        self.playbackSourceType = playbackSourceType
        self.playbackSourceId = playbackSourceId
    }

    /// The most specific identity the row has: its queue entry, then its playlist slot, then its
    /// video id. So a queue or a playlist holding the same song twice still yields unique ids in a
    /// SwiftUI `ForEach`. Equality (`==`) still compares every field.
    public var id: String { queueEntryId ?? setVideoId ?? videoId }

    /// Legacy derived flag: true if and only if ``queueTier`` is ``QueueTier/autoplay``.
    public var fromAutoplay: Bool { queueTier == .autoplay }

    /// ``durationText`` in milliseconds, or 0 when the row didn't state one.
    ///
    /// A row's duration is a display string, and anything that has to *reason* about the length
    /// needs it back as a quantity. Lyrics matching forced this: LRCLIB keys its exact lookup on
    /// the length and falls back to the closest fuzzy hit, so a zero duration doesn't miss — it
    /// silently matches the shortest edit of the song. Zero is the answer for anything that isn't
    /// a duration, so a caller has one thing to check.
    public var durationMillis: Int { DurationText.millis(from: durationText) }

    /// Artwork at `px` pixels square. See ``Artwork/resized(_:to:fallbackVideoId:)``.
    public func artworkAt(_ px: Int) -> String? {
        Artwork.resized(thumbnailUrl, to: px, fallbackVideoId: officialYouTubeFallbackVideoId)
    }

    /// ``artworkAt(_:)`` as a URL.
    public func artworkURL(at px: Int) -> URL? { artworkAt(px).flatMap(URL.init(string:)) }

    /// Uncropped artwork preserving the original aspect ratio (square album art, rectangular album
    /// covers, or official MV start thumbnail), sized so its longest edge is at most `px` pixels.
    public func uncroppedArtworkURL(maxPixels px: Int) -> URL? {
        Artwork.uncropped(thumbnailUrl, maxPixels: px, fallbackVideoId: officialYouTubeFallbackVideoId)
            .flatMap(URL.init(string:))
    }

    /// Valid YouTube `videoId` eligible for official MV start-thumbnail fallback (`maxresdefault.jpg`
    /// -> `sddefault.jpg` -> `hqdefault.jpg` -> `0.jpg`), excluding local/custom source tracks.
    public var officialYouTubeFallbackVideoId: String? {
        guard localUri == nil, !videoId.isEmpty, !videoId.hasPrefix("src:") else { return nil }
        return videoId
    }

    /// Canonical recording-version tags extracted from a track's title/artist so MV -> Official
    /// Album matching can enforce strict version parity (e.g. Live MV only matches an official
    /// Live album cut, Instrumental MV only matches an official Instrumental album cut).
    public enum RecordingVersionTag: String, Hashable, Sendable, CaseIterable {
        case live
        case instrumental
        case acoustic
        case remix
        case cover
    }

    /// Hard-blocked non-studio sources that NEVER have a clean studio/live album counterpart to
    /// swap to: TV/broadcast/variety official channels, amateur covers, tributes, parodies,
    /// nightcore/8D/sped-up/slowed/fancam/DJ mashups.
    public static func isHardNonStudioBlock(title: String, artist: String) -> Bool {
        let lowerTitle = title.lowercased()
        let lowerArtist = artist.lowercased()

        // TV / Broadcast / Variety / Live-session channels (artist/channel).
        let cjkChannelMarkers = [
            "湖南衛視", "湖南卫视", "芒果tv", "浙江衛視", "浙江卫视", "江蘇衛視", "江苏卫视",
            "東方衛視", "东方卫视", "央視", "央视", "cctv", "北京衛視", "北京卫视",
            "騰訊視頻", "腾讯视频", "愛奇藝", "爱奇艺", "優酷", "优酷", "bilibili",
            "公視", "民視", "三立", "中視", "華視", "台視", "八大電視", "tvbs",
            "東森", "东森", "tvb", "viu", "娛樂百分百", "聲林之王", "超級偶像",
            "星光大道", "歌手官方", "好聲音", "好声音", "夢想的聲音", "梦想的声音"
        ]
        for channel in cjkChannelMarkers where lowerArtist.contains(channel) {
            return true
        }

        let englishChannelMarkers = [
            "kbs", "mbc", "sbs", "mnet", "m2", "jtbc", "tvn", "dingo", "npr",
            "bbc", "mtv", "snl", "kexp", "audiotree", "boiler room", "cercle",
            "mahogany", "sofar", "sing king", "karafun", "tonight show", "late show",
            "jimmy fallon", "jimmy kimmel", "stephen colbert", "graham norton",
            "jools holland", "the first take", "a colors show", "saturday night live"
        ]
        for channel in englishChannelMarkers where containsASCIIWordOrPhrase(channel, in: lowerArtist) {
            return true
        }

        // Variety show titles, amateur covers, fan edits, DJ edits, vocal removals.
        let cjkHardMarkers = [
            "翻唱", "消音", "去人聲", "去人声", "直拍", "飯拍", "饭拍", "打歌",
            "綜藝", "综艺", "串燒", "串烧", "dj版", "dj舞曲", "慢搖", "慢摇",
            "二創", "二创", "我是歌手", "聲生不息", "声生不息", "天賜的聲音", "天赐的声音",
            "中國好聲音", "中国好声音", "蒙面唱將", "蒙面歌王", "我們的歌", "我们的歌",
            "時光音樂會", "时光音乐会", "樂隊的夏天", "乐队的夏天",
            "超級星光大道", "金曲獎", "金曲奖", "春晚", "紅白", "红白"
        ]
        for marker in cjkHardMarkers {
            if lowerTitle.contains(marker) || lowerArtist.contains(marker) {
                return true
            }
        }

        let englishHardMarkers = [
            "cover", "tribute", "parody", "sped up", "slowed", "nightcore",
            "8d audio", "8d", "lofi", "lo-fi", "acapella", "acappella", "a cappella",
            "vocals only", "vocal only", "fancam", "mashup", "bootleg", "dj",
            "tiny desk", "first take", "killing voice", "colors show", "live lounge",
            "vevo live", "mtv unplugged", "it's live", "its live"
        ]
        for phrase in englishHardMarkers {
            if containsASCIIWordOrPhrase(phrase, in: lowerTitle) || containsASCIIWordOrPhrase(phrase, in: lowerArtist) {
                return true
            }
        }
        return false
    }

    /// Extracts canonical recording-version tags (`live`, `instrumental`, `acoustic`, `remix`,
    /// `cover`) from `title` and `artist` so the strict official-audio matcher enforces exact
    /// version agreement (e.g. Live MV only matches an official Live album release, never a studio
    /// cut; Instrumental MV only matches an official Instrumental album release).
    public static func recordingVersionTags(title: String, artist: String = "") -> Set<RecordingVersionTag> {
        let lowerTitle = title.lowercased()
        let lowerArtist = artist.lowercased()
        var tags = Set<RecordingVersionTag>()

        let cjkLive = ["現場", "现场", "純享", "纯享", "演唱會", "演唱会", "音樂節", "音乐节", "舞台", "巡演"]
        if hasLivePerformanceMarker(rawTitle: title, lowerTitle: lowerTitle)
            || cjkLive.contains(where: { lowerTitle.contains($0) || lowerArtist.contains($0) })
            || containsASCIIWordOrPhrase("in concert", in: lowerTitle)
            || containsASCIIWordOrPhrase("concert", in: lowerTitle) {
            tags.insert(.live)
        }

        let cjkInst = ["伴奏", "純音樂", "纯音乐", "卡拉ok", "鋼琴版", "钢琴版", "純鋼琴", "纯钢琴"]
        let engInst = ["instrumental", "karaoke", "ktv", "backing track", "minus one"]
        if cjkInst.contains(where: { lowerTitle.contains($0) || lowerArtist.contains($0) })
            || engInst.contains(where: { containsASCIIWordOrPhrase($0, in: lowerTitle) || containsASCIIWordOrPhrase($0, in: lowerArtist) }) {
            tags.insert(.instrumental)
        }

        let cjkAcoustic = ["不插電", "不插电", "木吉他版"]
        let engAcoustic = ["acoustic", "unplugged"]
        if cjkAcoustic.contains(where: { lowerTitle.contains($0) })
            || engAcoustic.contains(where: { containsASCIIWordOrPhrase($0, in: lowerTitle) }) {
            tags.insert(.acoustic)
        }

        let engRemix = ["remix", "remixes", "rmx"]
        if engRemix.contains(where: { containsASCIIWordOrPhrase($0, in: lowerTitle) })
            || lowerTitle.contains("改編版") || lowerTitle.contains("改编版") {
            tags.insert(.remix)
        }

        if lowerTitle.contains("翻唱") || lowerArtist.contains("翻唱")
            || containsASCIIWordOrPhrase("cover", in: lowerTitle)
            || containsASCIIWordOrPhrase("cover", in: lowerArtist)
            || containsASCIIWordOrPhrase("tribute", in: lowerTitle)
            || containsASCIIWordOrPhrase("tribute", in: lowerArtist) {
            tags.insert(.cover)
        }

        return tags
    }

    /// True when `title` or `artist` signals any non-studio recording (hard-blocked broadcast/cover
    /// OR version-tagged Live/Instrumental/Acoustic/Remix/Cover).
    public static func isNonStudioRecording(title: String, artist: String) -> Bool {
        isHardNonStudioBlock(title: title, artist: artist)
            || !recordingVersionTags(title: title, artist: artist).isEmpty
    }

    private static func isASCIIAlnum(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }

    private static func containsASCIIWordOrPhrase(_ phrase: String, in lower: String) -> Bool {
        var searchStart = lower.startIndex
        while let range = lower.range(of: phrase, range: searchStart..<lower.endIndex) {
            let leftOK = range.lowerBound == lower.startIndex || !isASCIIAlnum(lower[lower.index(before: range.lowerBound)])
            let rightOK = range.upperBound == lower.endIndex || !isASCIIAlnum(lower[range.upperBound])
            if leftOK && rightOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func hasLivePerformanceMarker(rawTitle: String, lowerTitle: String) -> Bool {
        // Explicit uppercase "LIVE" token (e.g. "Song LIVE", "[LIVE]").
        var searchStart = rawTitle.startIndex
        while let range = rawTitle.range(of: "LIVE", range: searchStart..<rawTitle.endIndex) {
            let leftOK = range.lowerBound == rawTitle.startIndex || !isASCIIAlnum(rawTitle[rawTitle.index(before: range.lowerBound)])
            let rightOK = range.upperBound == rawTitle.endIndex || !isASCIIAlnum(rawTitle[range.upperBound])
            if leftOK && rightOK { return true }
            searchStart = range.upperBound
        }
        // Explicit live-performance phrases.
        let livePhrases = [
            "live at", "live from", "live in", "live on", "live session", "live sessions",
            "live performance", "live version", "live video", "live audio", "live show",
            "live tour", "live 19", "live 20", "on stage", "bbc radio"
        ]
        for phrase in livePhrases where containsASCIIWordOrPhrase(phrase, in: lowerTitle) {
            return true
        }
        // Bracketed or separator-prefixed/trailing "live" token (e.g. "(Live)", "- Live", "| Live").
        let openDelimiters: Set<Character> = ["(", "[", "（", "【", "-", "–", "—", "|", "/", "@"]
        let closeDelimiters: Set<Character> = [")", "]", "）", "】", "-", "–", "—", "|", "/"]
        var idx = lowerTitle.startIndex
        while let range = lowerTitle.range(of: "live", range: idx..<lowerTitle.endIndex) {
            let leftOK = range.lowerBound == lowerTitle.startIndex || !isASCIIAlnum(lowerTitle[lowerTitle.index(before: range.lowerBound)])
            let rightOK = range.upperBound == lowerTitle.endIndex || !isASCIIAlnum(lowerTitle[range.upperBound])
            if leftOK && rightOK {
                // Preceded by bracket or separator (skipping whitespace)
                var prev = range.lowerBound
                while prev > lowerTitle.startIndex {
                    let before = lowerTitle.index(before: prev)
                    if lowerTitle[before].isWhitespace {
                        prev = before
                    } else {
                        if openDelimiters.contains(lowerTitle[before]) { return true }
                        break
                    }
                }
                // Trailing "live" or followed by closing bracket/separator (skipping whitespace)
                var next = range.upperBound
                while next < lowerTitle.endIndex && lowerTitle[next].isWhitespace {
                    next = lowerTitle.index(after: next)
                }
                if next == lowerTitle.endIndex || closeDelimiters.contains(lowerTitle[next]) {
                    return true
                }
            }
            idx = range.upperBound
        }
        return false
    }

    /// Single source of truth across SongRow, MiniPlayer, QueuePanel, Charts, Lyrics header, and
    /// Full Player for whether this song displays as a 16:9 widescreen MV cover versus a 1:1 album
    /// square. Guarantees identical cover shape for the same track on every surface in the app.
    public var isWidescreenMVCover: Bool {
        if Artwork.hasSquareGoogleHint(thumbnailUrl) {
            return false
        }
        if Artwork.isYouTubeVideoThumbnail(thumbnailUrl) {
            return true
        }
        if Artwork.hasWidescreenGoogleHint(thumbnailUrl) {
            return true
        }
        return isVideo
    }

    /// True when this YouTube row is a music video (or a playlist/chart entry disguised as a song
    /// with an explicit MV/video title or `i.ytimg.com` video thumbnail and no linked album) that
    /// is eligible for strict official-album matching when `preferMusicOnly` is enabled.
    /// Hard-blocked TV/variety/cover/amateur uploads are skipped immediately; Live/Instrumental/
    /// Acoustic/Remix MVs proceed only to strict version-locked official album matching.
    public var needsOfficialAudioLookup: Bool {
        if localUri != nil || videoId.hasPrefix("src:") { return false }
        if Self.isHardNonStudioBlock(title: title, artist: artist) { return false }
        if isVideo { return true }
        // Official album-linked YouTube Music ATV tracks already carry an albumId and 1:1 art.
        guard albumId == nil else { return false }
        let lowerTitle = title.lowercased()
        let mvMarkers = [
            "official music video", "official mv", "music video", "official video",
            "[mv]", "(mv)", "【mv】", "（mv）", "[m/v]", "(m/v)", "【m/v】", "（m/v）",
            "音樂錄影帶", "官方mv", "官方完整版mv", "完整版mv", "official lyric video",
            "lyric video", "official visualizer"
        ]
        if mvMarkers.contains(where: { lowerTitle.contains($0) }) {
            return true
        }
        if let thumb = thumbnailUrl?.lowercased(), thumb.contains("i.ytimg.com/vi/") {
            return true
        }
        return false
    }

    /// The first credited artist. See ``ArtistCredit/primary(of:)``.
    public var primaryArtist: String { ArtistCredit.primary(of: artist) }

    /// Whether a row is the track the player is on, for the now-playing highlight.
    ///
    /// Title and credit, matched exactly, and nothing else. Every id a row could be matched on
    /// instead is scoped to where the row came from and lies across that boundary: a set-video-id
    /// names a slot in one playlist (two playlists hand the same one to unrelated tracks), and the
    /// same recording arrives with different video ids from a download, a local file and a source.
    /// The cost is that an album track and its compilation appearance both light up — the
    /// highlight means "this is the song you are hearing", not "this queue entry".
    ///
    /// The player's own queue must not use this; it matches on position.
    public func isSameTrackAs(_ other: Song?) -> Bool {
        guard let other else { return false }
        return title == other.title && artist == other.artist
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case videoId, title, artist, thumbnailUrl, durationText, artistId, artistIds, albumId, albumName
        case isVideo, isVideoOrigin, setVideoId, queueTier, queueEntryId, radioName, localUri
        case downloadFormat, localPath, localDateAddedSeconds, localDateModifiedSeconds
        case sourceQuality, isExplicit, playbackSource, playbackSourceType, playbackSourceId
        /// Written by builds that predate ``queueTier``; read only.
        case fromAutoplay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoId = try c.decode(String.self, forKey: .videoId)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        thumbnailUrl = try c.decodeIfPresent(String.self, forKey: .thumbnailUrl)
        durationText = try c.decodeIfPresent(String.self, forKey: .durationText)
        artistId = try c.decodeIfPresent(String.self, forKey: .artistId)
        artistIds = try c.decodeIfPresent([String].self, forKey: .artistIds)
        albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        albumName = try c.decodeIfPresent(String.self, forKey: .albumName)
        isVideo = try c.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        isVideoOrigin = try c.decodeIfPresent(Bool.self, forKey: .isVideoOrigin) ?? isVideo
        setVideoId = try c.decodeIfPresent(String.self, forKey: .setVideoId)
        // Unknown tier names (a newer build) fall back rather than failing the whole queue.
        if let tier = try? c.decodeIfPresent(QueueTier.self, forKey: .queueTier) {
            queueTier = tier
        } else if (try? c.decodeIfPresent(Bool.self, forKey: .fromAutoplay)) == true {
            queueTier = .autoplay
        } else {
            queueTier = .context
        }
        queueEntryId = try c.decodeIfPresent(String.self, forKey: .queueEntryId)
        radioName = try c.decodeIfPresent(String.self, forKey: .radioName)
        localUri = try c.decodeIfPresent(String.self, forKey: .localUri)
        downloadFormat = try c.decodeIfPresent(String.self, forKey: .downloadFormat)
        localPath = try c.decodeIfPresent(String.self, forKey: .localPath)
        localDateAddedSeconds = try c.decodeIfPresent(Int64.self, forKey: .localDateAddedSeconds)
        localDateModifiedSeconds = try c.decodeIfPresent(Int64.self, forKey: .localDateModifiedSeconds)
        sourceQuality = (try? c.decodeIfPresent(SourceQuality.self, forKey: .sourceQuality)) ?? nil
        isExplicit = try c.decodeIfPresent(Bool.self, forKey: .isExplicit)
        playbackSource = try c.decodeIfPresent(String.self, forKey: .playbackSource)
        playbackSourceType = (try? c.decodeIfPresent(PlaybackSourceType.self, forKey: .playbackSourceType)) ?? nil
        playbackSourceId = try c.decodeIfPresent(String.self, forKey: .playbackSourceId)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(videoId, forKey: .videoId)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encodeIfPresent(thumbnailUrl, forKey: .thumbnailUrl)
        try c.encodeIfPresent(durationText, forKey: .durationText)
        try c.encodeIfPresent(artistId, forKey: .artistId)
        try c.encodeIfPresent(artistIds, forKey: .artistIds)
        try c.encodeIfPresent(albumId, forKey: .albumId)
        try c.encodeIfPresent(albumName, forKey: .albumName)
        try c.encode(isVideo, forKey: .isVideo)
        try c.encode(isVideoOrigin, forKey: .isVideoOrigin)
        try c.encodeIfPresent(setVideoId, forKey: .setVideoId)
        try c.encode(queueTier, forKey: .queueTier)
        try c.encodeIfPresent(queueEntryId, forKey: .queueEntryId)
        try c.encodeIfPresent(radioName, forKey: .radioName)
        try c.encodeIfPresent(localUri, forKey: .localUri)
        try c.encodeIfPresent(downloadFormat, forKey: .downloadFormat)
        try c.encodeIfPresent(localPath, forKey: .localPath)
        try c.encodeIfPresent(localDateAddedSeconds, forKey: .localDateAddedSeconds)
        try c.encodeIfPresent(localDateModifiedSeconds, forKey: .localDateModifiedSeconds)
        try c.encodeIfPresent(sourceQuality, forKey: .sourceQuality)
        try c.encodeIfPresent(isExplicit, forKey: .isExplicit)
        try c.encodeIfPresent(playbackSource, forKey: .playbackSource)
        try c.encodeIfPresent(playbackSourceType, forKey: .playbackSourceType)
        try c.encodeIfPresent(playbackSourceId, forKey: .playbackSourceId)
    }
}

// MARK: - Artwork

/// Artwork sizing for YouTube-served images.
///
/// YouTube serves every size from one URL via a `w<n>-h<n>` hint, so the size an image is fetched
/// at is the caller's to choose, in both directions. Up: the advertised size is far short of what a
/// full-screen player draws, and source images run to about 1400 px, so asking for more is free and
/// sharper. Down: a row thumbnail left at the advertised size costs an order of magnitude more bytes
/// than the square it fills (84 kB against 7.8 kB, measured on the same cover).
///
/// Video thumbnails carry no hint and are returned unchanged.
public enum Artwork {
    /// Auto-generated mid-video YouTube frame capture filenames that must NEVER be displayed as
    /// track/MV artwork (only the official custom/start thumbnail is permitted).
    private static let randomYouTubeFrameNames: Set<String> = [
        "1.jpg", "2.jpg", "3.jpg",
        "hq1.jpg", "hq2.jpg", "hq3.jpg",
        "mq1.jpg", "mq2.jpg", "mq3.jpg",
        "sd1.jpg", "sd2.jpg", "sd3.jpg",
        "maxres1.jpg", "maxres2.jpg", "maxres3.jpg",
        "1.webp", "2.webp", "3.webp",
        "hq1.webp", "hq2.webp", "hq3.webp",
        "mq1.webp", "mq2.webp", "mq3.webp",
        "sd1.webp", "sd2.webp", "sd3.webp",
        "maxres1.webp", "maxres2.webp", "maxres3.webp",
    ]

    /// True when `url` points to a YouTube auto-extracted mid-video frame capture (`/1.jpg`–`/3.jpg`,
    /// `/hq1`–`/hq3`, `/mq1`–`/mq3`, `/sd1`–`/sd3`, `/maxres1`–`/maxres3`).
    public static func isRandomYouTubeFrame(_ url: String) -> Bool {
        let lower = url.lowercased()
        guard lower.contains("i.ytimg.com/") || lower.contains("img.youtube.com/") else { return false }
        let noQuery = lower.split(separator: "?", maxSplits: 1).first.map(String.init) ?? lower
        let noFragment = noQuery.split(separator: "#", maxSplits: 1).first.map(String.init) ?? noQuery
        guard let slash = noFragment.lastIndex(of: "/") else { return false }
        let filename = String(noFragment[noFragment.index(after: slash)...])
        return randomYouTubeFrameNames.contains(filename)
    }

    /// Extracts `<videoId>` from a YouTube thumbnail URL (`.../vi/<id>/...` or `.../vi_webp/<id>/...`).
    public static func youtubeVideoId(fromThumbnailURL raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.contains("i.ytimg.com/") || lower.contains("img.youtube.com/") else { return nil }
        for marker in ["/vi/", "/vi_webp/"] {
            if let range = lower.range(of: marker) {
                let tail = raw[range.upperBound...]
                let idPart = tail.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
                let id = String(idPart)
                if !id.isEmpty { return id }
            }
        }
        return nil
    }

    /// Official high-res custom start thumbnail URL for a YouTube video (`1280×720`, zero black bars).
    public static func officialYouTubeStartThumbnail(videoId: String) -> String {
        "https://i.ytimg.com/vi/\(videoId)/maxresdefault.jpg"
    }

    /// Sanitizes any thumbnail URL:
    /// - Rejects mid-video random YouTube frames (`/1.jpg`–`/3.jpg`, `/hq1`–`/sd3`) and rewrites any
    ///   YouTube `i.ytimg.com` thumbnail to the official start thumbnail (`maxresdefault.jpg`).
    /// - Preserves official `googleusercontent.com` / `ggpht.com` main thumbnails untouched.
    /// - Falls back to `maxresdefault.jpg` for `fallbackVideoId` when `raw` is missing/blank.
    public static func officialPrimaryURL(_ raw: String?, fallbackVideoId: String? = nil) -> String? {
        if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let ytId = youtubeVideoId(fromThumbnailURL: trimmed) {
                return officialYouTubeStartThumbnail(videoId: ytId)
            }
            if isRandomYouTubeFrame(trimmed) {
                if let fallbackVideoId, !fallbackVideoId.isEmpty, !fallbackVideoId.hasPrefix("src:") {
                    return officialYouTubeStartThumbnail(videoId: fallbackVideoId)
                }
                return nil
            }
            return trimmed
        }
        if let fallbackVideoId, !fallbackVideoId.isEmpty, !fallbackVideoId.hasPrefix("src:") {
            return officialYouTubeStartThumbnail(videoId: fallbackVideoId)
        }
        return nil
    }

    /// Ordered official start-thumbnail fallback ladder when `maxresdefault.jpg` returns HTTP 404:
    /// `sddefault.jpg` -> `hqdefault.jpg` -> `0.jpg` (strictly official custom/main covers; never
    /// mid-video random frames `/1.jpg`–`/3.jpg`).
    public static func youtubeFallbackURLs(for url: URL) -> [URL] {
        let s = url.absoluteString
        guard let ytId = youtubeVideoId(fromThumbnailURL: s) else { return [] }
        let lower = s.lowercased()
        let ladder: [String]
        if lower.contains("/maxresdefault.") {
            ladder = ["sddefault.jpg", "hqdefault.jpg", "0.jpg"]
        } else if lower.contains("/sddefault.") {
            ladder = ["hqdefault.jpg", "0.jpg"]
        } else if lower.contains("/hqdefault.") {
            ladder = ["0.jpg"]
        } else if lower.contains("/0.") {
            ladder = []
        } else {
            ladder = ["sddefault.jpg", "hqdefault.jpg", "0.jpg"]
        }
        return ladder.compactMap { URL(string: "https://i.ytimg.com/vi/\(ytId)/\($0)") }
    }

    /// `url` with its size hint replaced by `w<px>-h<px>`, sanitizing any random YouTube frame URL.
    public static func resized(_ url: String?, to px: Int, fallbackVideoId: String? = nil) -> String? {
        guard let primary = officialPrimaryURL(url, fallbackVideoId: fallbackVideoId) else { return nil }
        return primary.replacing(sizeHint, with: "w\(px)-h\(px)")
    }

    /// True when `urlString` points to YouTube's video thumbnail CDN (`i.ytimg.com` / `img.youtube.com`).
    public static func isYouTubeVideoThumbnail(_ urlString: String?) -> Bool {
        guard let lower = urlString?.lowercased() else { return false }
        return lower.contains("i.ytimg.com/") || lower.contains("img.youtube.com/")
    }

    /// Parses an explicit `w<W>-h<H>` dimension hint from a Google `googleusercontent.com` /
    /// `ggpht.com` thumbnail URL using pure character scanning (zero regex).
    public static func parsedGoogleSizeHint(in urlString: String?) -> (width: Int, height: Int)? {
        guard let urlString,
              let eqIndex = urlString.lastIndex(of: "=") else { return nil }
        let params = urlString[urlString.index(after: eqIndex)...]
        let tokens = params.split(separator: "-")
        var width: Int?
        var height: Int?
        for token in tokens {
            if token.hasPrefix("w"), let v = Int(token.dropFirst()), v > 0 {
                width = v
            } else if token.hasPrefix("h"), let v = Int(token.dropFirst()), v > 0 {
                height = v
            }
        }
        if let width, let height { return (width, height) }
        return nil
    }

    /// True when a `googleusercontent.com` / `ggpht.com` URL explicitly specifies square `w == h`
    /// dimensions (within 10% tolerance), e.g. `=w120-h120-l90-rj` or `=w544-h544-l90-rj`.
    public static func hasSquareGoogleHint(_ urlString: String?) -> Bool {
        guard let hint = parsedGoogleSizeHint(in: urlString) else { return false }
        let hi = max(hint.width, hint.height)
        return abs(hint.width - hint.height) <= max(hi / 10, 1)
    }

    /// True when a `googleusercontent.com` / `ggpht.com` URL explicitly specifies widescreen
    /// dimensions (`width / height > 1.22`), e.g. `=w226-h127-l90-rj` or `=w544-h306-l90-rj`.
    public static func hasWidescreenGoogleHint(_ urlString: String?) -> Bool {
        guard let hint = parsedGoogleSizeHint(in: urlString) else { return false }
        return Double(hint.width) / Double(hint.height) > 1.22
    }

    /// `url` rewritten to upgrade ONLY the resolution of the exact same cover image (never swapping
    /// to another image subject):
    /// - Google / YouTube Music (`googleusercontent.com`, `ggpht.com`):
    ///   - If the original URL already carries square dimensions (`w == h`, e.g. `=w120-h120-l90-rj`),
    ///     upgrades to `=w<px>-h<px>-l<quality>-rj` (capped at 1200 px for player clarity) so the
    ///     exact same 1:1 framing is preserved without unexpectedly revealing an uncropped wide banner.
    ///   - If the original URL is rectangular (`w != h`, e.g. 16:9 `=w226-h127`) or carries no `w-h`
    ///     hint, upgrades to `=s<px>-l<quality>-rj`, keeping its native aspect ratio intact.
    /// - YouTube video thumbnails (`i.ytimg.com/vi/<videoId>/...`): strictly keeps the same
    ///   `<videoId>` and selects `maxresdefault.jpg`, filtering out random mid-video frames
    ///   (`/1.jpg`–`/3.jpg`, `/hq1`–`/sd3`); callers fall back through ``youtubeFallbackURLs(for:)``
    ///   (`sddefault.jpg` -> `hqdefault.jpg` -> `0.jpg`) on 404.
    public static func uncropped(_ url: String?, maxPixels px: Int, fallbackVideoId: String? = nil) -> String? {
        guard let primary = officialPrimaryURL(url, fallbackVideoId: fallbackVideoId) else { return nil }
        let lower = primary.lowercased()
        if lower.contains("googleusercontent.com") || lower.contains("ggpht.com") {
            let quality = px >= 500 ? 95 : 90
            let isSquareOriginal = hasSquareGoogleHint(primary)
            let prefix: String
            if let eqIndex = primary.lastIndex(of: "=") {
                prefix = String(primary[..<eqIndex])
            } else {
                prefix = primary
            }
            if isSquareOriginal {
                let side = min(px, 1200)
                return "\(prefix)=w\(side)-h\(side)-l\(quality)-rj"
            }
            return "\(prefix)=s\(px)-l\(quality)-rj"
        }
        return primary
    }

    /// True when an image's natural aspect ratio is genuinely rectangular (outside `0.90...1.12`)
    /// rather than square 1:1 album artwork.
    public static func isRectangularCover(width: Double, height: Double) -> Bool {
        guard width > 0, height > 0 else { return false }
        let ratio = width / height
        return ratio < 0.90 || ratio > 1.12
    }

    /// True when `urlString` is a 4:3 YouTube fallback thumbnail (`sddefault.jpg` 640×480,
    /// `hqdefault.jpg` 480×360, or `0.jpg` 480×360) that carries baked-in top/bottom black letterbox
    /// bars around a 16:9 frame. Cropping such frames gently to 16:9 removes ONLY the top/bottom black
    /// bars while preserving 100% of the horizontal composition.
    public static func isLetterboxedYouTube4x3(width: Double, height: Double, urlString: String?) -> Bool {
        guard width > 0, height > 0 else { return false }
        let ratio = width / height
        guard ratio >= 1.22 && ratio <= 1.45 else { return false }
        guard let lower = urlString?.lowercased(),
              lower.contains("i.ytimg.com/") || lower.contains("img.youtube.com/") else {
            return false
        }
        return true
    }

    /// Extra center zoom factor to crop baked-in top/bottom black letterbox bars off fallback 4:3
    /// YouTube video thumbnails (`hqdefault.jpg`, `sddefault.jpg`, `0.jpg`) when rendered inside a
    /// strict square `.fill` surface.
    public static func letterboxCropScale(width: Double, height: Double, urlString: String?) -> Double {
        isLetterboxedYouTube4x3(width: width, height: height, urlString: urlString) ? 1.36 : 1.0
    }

    /// Built once: every cover a list row draws comes through here on the main thread, and a regex
    /// built per call is compiled again on its first match. Shared across threads, which a Regex
    /// allows: it is immutable, and compiles its program once, atomically.
    nonisolated(unsafe) private static let sizeHint = #/w\d+-h\d+/#
}

/// The artwork size ladder, in pixels. One value per surface rather than per row height, so
/// surfaces that draw the same size share a cache entry instead of each fetching its own.
public enum ArtworkSize {
    /// A list row: 52 pt at most, so about 140 px on a 3x screen, rounded up.
    public static let row = 160
    /// A shelf card: 166 pt wide, a little under 450 px at 3x.
    public static let card = 480
    /// A page header, drawn near enough full width.
    public static let header = 720
    /// Handed to the lock screen / Now Playing info / CarPlay (Android's notification size).
    /// Generous because those surfaces draw it large and never fetch a better copy later.
    public static let lockScreen = 544
    /// The full player, and the largest rung. The widget picks its size off this ladder too, so a
    /// large widget and an open player fetch the same cover once and agree on whether it exists.
    public static let player = 1200
}

// MARK: - Duration text

/// Conversions between YouTube-style duration strings (`"3:45"`, `"1:02:33"`) and quantities.
public enum DurationText {
    /// `M:SS` or `H:MM:SS` in milliseconds; 0 for nil, blank, or anything that isn't a duration.
    /// Whitespace around and inside the fields is tolerated. Never negative.
    public static func millis(from text: String?) -> Int {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return 0
        }
        var numbers: [Int] = []
        for part in trimmed.split(separator: ":", omittingEmptySubsequences: false) {
            guard let value = Int(part.trimmingCharacters(in: .whitespaces)) else { return 0 }
            numbers.append(value)
        }
        let seconds: Int
        switch numbers.count {
        case 2: seconds = numbers[0] * 60 + numbers[1]
        case 3: seconds = numbers[0] * 3_600 + numbers[1] * 60 + numbers[2]
        default: return 0
        }
        return max(seconds * 1_000, 0)
    }

    /// `"M:SS"` for a length in milliseconds, the form every Android source formatter used
    /// (minutes are not rolled into hours: 75 minutes is `"75:00"`). Negative input formats as 0.
    public static func format(millis: Int) -> String {
        format(seconds: max(millis, 0) / 1_000)
    }

    /// `"M:SS"` for a length in whole seconds.
    public static func format(seconds: Int) -> String {
        let total = max(seconds, 0)
        let secs = total % 60
        return "\(total / 60):\(secs < 10 ? "0" : "")\(secs)"
    }
}

// MARK: - Artist credits

/// Helpers on artist credit strings.
public enum ArtistCredit {
    /// The first credited artist, for services that don't handle joint credits well (Last.fm,
    /// ListenBrainz). Splits on `,`, ` & ` and the full-width ` ＆ `; the original value is kept
    /// when there is no separator, so names such as "AC/DC" remain intact.
    public static func primary(of credit: String) -> String {
        let separator = #/\s*,\s*|\s+&\s+|\s+＆\s+/#
        guard let match = credit.firstMatch(of: separator) else {
            return blankFallback(credit.trimmingCharacters(in: .whitespaces), credit)
        }
        let first = credit[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
        return blankFallback(first, credit)
    }

    private static func blankFallback(_ value: String, _ original: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? original : value
    }
}
