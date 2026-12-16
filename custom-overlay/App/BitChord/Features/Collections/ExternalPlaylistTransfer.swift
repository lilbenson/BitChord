import BitChordCore
import InnerTube
import SwiftUI
import UIKit

// MARK: - Data Models

struct ImportedTrack: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let artist: String
    let album: String?
}

struct ParsedExternalPlaylist: Sendable {
    let suggestedTitle: String?
    let tracks: [ImportedTrack]
}

enum ExternalImportError: LocalizedError {
    case emptyInput
    case networkFailed(String)
    case noTracksFound

    var errorDescription: String? {
        let tc = LanguageBundle.isTraditionalChinese
        switch self {
        case .emptyInput:
            return tc ? "請先貼上 Apple Music / Spotify 歌單連結，或輸入「歌名 - 歌手」清單。" : "Paste an Apple Music / Spotify playlist URL or a list of tracks first."
        case .networkFailed(let detail):
            return tc ? "無法讀取網頁內容（\(detail)）。請確認歌單為公開連結。" : "Could not load playlist page (\(detail)). Make sure the playlist is public."
        case .noTracksFound:
            return tc ? "找不到可匯入的歌曲，請確認連結為公開歌單或檢查文字格式（歌名 - 歌手）。" : "No tracks found. Check that the link is a public playlist or use 'Title - Artist' lines."
        }
    }
}

// MARK: - Parser (Apple Music / Spotify / Plain Text & CSV — Zero Regex)

enum ExternalPlaylistParser {
    private static let browserUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static func parse(input: String) async throws -> ParsedExternalPlaylist {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ExternalImportError.emptyInput }

        // Single-line URL detection (Apple Music / Spotify / generic playlist page).
        if !trimmed.contains("\n"), let url = extractURL(from: trimmed) {
            return try await parseURL(url)
        }

        let parsed = await Task.detached(priority: .userInitiated) {
            parseTextLines(trimmed)
        }.value
        guard !parsed.tracks.isEmpty else { throw ExternalImportError.noTracksFound }
        return parsed
    }

    private static func extractURL(from text: String) -> URL? {
        for token in text.split(whereSeparator: \.isWhitespace) {
            let s = String(token)
            if (s.lowercased().hasPrefix("https://") || s.lowercased().hasPrefix("http://")),
               let url = URL(string: s), url.host != nil {
                return url
            }
        }
        return nil
    }

    private static func parseURL(_ url: URL) async throws -> ParsedExternalPlaylist {
        let host = (url.host ?? "").lowercased()
        if host.contains("spotify.com") || host.contains("spotify.link") || host.contains("spoti.fi") {
            return try await parseSpotify(url)
        }
        if host.contains("music.apple.com") {
            return try await parseAppleMusic(url)
        }
        // Generic webpage fallback: try JSON-LD MusicPlaylist / MusicRecording.
        let (html, _) = try await fetchHTML(url)
        let parsed = await Task.detached(priority: .userInitiated) {
            parseGenericJSONLD(html: html)
        }.value
        guard !parsed.tracks.isEmpty else { throw ExternalImportError.noTracksFound }
        return parsed
    }

    private static func fetchHTML(_ url: URL) async throws -> (String, URL) {
        var request = URLRequest(url: url)
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-TW,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 18
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
                throw ExternalImportError.networkFailed("HTTP \(http.statusCode)")
            }
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return (html, response.url ?? url)
        } catch let error as ExternalImportError {
            throw error
        } catch {
            throw ExternalImportError.networkFailed(error.localizedDescription)
        }
    }

    // MARK: Spotify (Embed __NEXT_DATA__ + Fallback Meta/JSON-LD)

    private static func parseSpotify(_ originalURL: URL) async throws -> ParsedExternalPlaylist {
        var targetURL = originalURL
        let host = (originalURL.host ?? "").lowercased()
        // Follow short links (`spotify.link`, `spoti.fi`) first to recover the canonical playlist/album ID.
        if !host.contains("open.spotify.com") {
            let (_, finalURL) = try await fetchHTML(originalURL)
            targetURL = finalURL
        }

        if let embedURL = spotifyEmbedURL(from: targetURL),
           let (embedHTML, _) = try? await fetchHTML(embedURL) {
            let parsed = await Task.detached(priority: .userInitiated) {
                parseSpotifyEmbed(html: embedHTML)
            }.value
            if !parsed.tracks.isEmpty {
                return parsed
            }
        }

        // Fallback to standard Spotify page JSON-LD / meta tags.
        let (html, _) = try await fetchHTML(targetURL)
        let fallback = await Task.detached(priority: .userInitiated) {
            parseGenericJSONLD(html: html)
        }.value
        guard !fallback.tracks.isEmpty else { throw ExternalImportError.noTracksFound }
        return fallback
    }

    private static func spotifyEmbedURL(from url: URL) -> URL? {
        let components = url.pathComponents.filter { $0 != "/" }
        for idx in components.indices {
            let part = components[idx].lowercased()
            if (part == "playlist" || part == "album"), idx + 1 < components.count {
                let rawId = components[idx + 1]
                guard !rawId.isEmpty else { continue }
                return URL(string: "https://open.spotify.com/embed/\(part)/\(rawId)")
            }
        }
        return nil
    }

    private static func parseSpotifyEmbed(html: String) -> ParsedExternalPlaylist {
        guard let script = extractScriptBody(in: html, marker: "id=\"__NEXT_DATA__\""),
              let data = script.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ParsedExternalPlaylist(suggestedTitle: nil, tracks: [])
        }
        let props = root["props"] as? [String: Any]
        let pageProps = props?["pageProps"] as? [String: Any]
        let state = pageProps?["state"] as? [String: Any]
        let stateData = state?["data"] as? [String: Any]
        let entity = stateData?["entity"] as? [String: Any]

        let playlistName = cleanTitle((entity?["name"] as? String) ?? (entity?["title"] as? String))
        let rawList = entity?["trackList"] as? [[String: Any]] ?? []
        var tracks: [ImportedTrack] = []
        tracks.reserveCapacity(rawList.count)
        for (idx, item) in rawList.enumerated() {
            let title = decodeHTMLEntities((item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            let subtitle = decodeHTMLEntities((item["subtitle"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            guard !title.isEmpty else { continue }
            tracks.append(ImportedTrack(id: idx, title: title, artist: subtitle, album: nil))
        }
        return ParsedExternalPlaylist(suggestedTitle: playlistName, tracks: tracks)
    }

    // MARK: Apple Music (JSON-LD + serialized-server-data)

    private static func parseAppleMusic(_ url: URL) async throws -> ParsedExternalPlaylist {
        let (html, _) = try await fetchHTML(url)
        let parsed = await Task.detached(priority: .userInitiated) {
            var result = parseGenericJSONLD(html: html)
            if result.tracks.isEmpty {
                result = parseAppleSerializedData(html: html, fallbackTitle: result.suggestedTitle)
            }
            return result
        }.value
        guard !parsed.tracks.isEmpty else { throw ExternalImportError.noTracksFound }
        return parsed
    }

    private static func parseAppleSerializedData(html: String, fallbackTitle: String?) -> ParsedExternalPlaylist {
        let title = fallbackTitle ?? extractMetaTitle(html: html)
        guard let script = extractScriptBody(in: html, marker: "id=\"serialized-server-data\""),
              let data = script.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return ParsedExternalPlaylist(suggestedTitle: title, tracks: [])
        }

        var collected: [ImportedTrack] = []
        var seen: Set<String> = []

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let attrs = dict["attributes"] as? [String: Any],
                   let name = attrs["name"] as? String,
                   let artist = attrs["artistName"] as? String,
                   !name.isEmpty, !artist.isEmpty {
                    let kind = (dict["type"] as? String ?? "").lowercased()
                    let isSongLike = kind.isEmpty || kind.contains("song") || kind.contains("track") || attrs["durationInMillis"] != nil
                    if isSongLike {
                        let cleanName = decodeHTMLEntities(name.trimmingCharacters(in: .whitespacesAndNewlines))
                        let cleanArtist = decodeHTMLEntities(artist.trimmingCharacters(in: .whitespacesAndNewlines))
                        let album = (attrs["albumName"] as? String).map { decodeHTMLEntities($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        let key = "\(cleanName.lowercased())|\(cleanArtist.lowercased())"
                        if seen.insert(key).inserted {
                            collected.append(ImportedTrack(id: collected.count, title: cleanName, artist: cleanArtist, album: album?.isEmpty == true ? nil : album))
                        }
                    }
                } else if let titleStr = dict["title"] as? String,
                          let subtitleLinks = dict["subtitleLinks"] as? [[String: Any]],
                          let firstArtist = subtitleLinks.first?["title"] as? String,
                          dict["duration"] != nil || dict["playAction"] != nil {
                    let cleanName = decodeHTMLEntities(titleStr.trimmingCharacters(in: .whitespacesAndNewlines))
                    let cleanArtist = decodeHTMLEntities(firstArtist.trimmingCharacters(in: .whitespacesAndNewlines))
                    let tertiary = (dict["tertiaryLinks"] as? [[String: Any]])?.first?["title"] as? String
                    let key = "\(cleanName.lowercased())|\(cleanArtist.lowercased())"
                    if !cleanName.isEmpty, !cleanArtist.isEmpty, seen.insert(key).inserted {
                        collected.append(ImportedTrack(id: collected.count, title: cleanName, artist: cleanArtist, album: tertiary))
                    }
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for element in array { walk(element) }
            }
        }

        walk(root)
        return ParsedExternalPlaylist(suggestedTitle: title, tracks: collected)
    }

    // MARK: Generic JSON-LD Extractor

    private static func parseGenericJSONLD(html: String) -> ParsedExternalPlaylist {
        let scripts = extractAllScriptBodies(in: html, marker: "application/ld+json")
        var playlistTitle: String? = extractMetaTitle(html: html)
        var tracks: [ImportedTrack] = []
        var seen: Set<String> = []

        func ingestRecording(_ dict: [String: Any]) {
            guard let rawName = dict["name"] as? String else { return }
            let name = decodeHTMLEntities(rawName.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !name.isEmpty else { return }
            let artist = extractPersonOrGroupName(dict["byArtist"] ?? dict["author"] ?? dict["creator"])
            let album = extractPersonOrGroupName(dict["inAlbum"])
            let key = "\(name.lowercased())|\(artist.lowercased())"
            guard seen.insert(key).inserted else { return }
            tracks.append(ImportedTrack(
                id: tracks.count,
                title: name,
                artist: artist,
                album: album.isEmpty ? nil : album
            ))
        }

        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                let typeVal = (dict["@type"] as? String ?? "").lowercased()
                if (typeVal.contains("playlist") || typeVal.contains("album")),
                   let name = cleanTitle(dict["name"] as? String) {
                    playlistTitle = name
                }
                if typeVal.contains("musicrecording") || typeVal == "song" {
                    ingestRecording(dict)
                }
                if let trackList = dict["track"] as? [[String: Any]] {
                    for t in trackList { ingestRecording(t) }
                } else if let trackObj = dict["track"] as? [String: Any] {
                    if let items = trackObj["itemListElement"] as? [[String: Any]] {
                        for item in items {
                            if let inner = item["item"] as? [String: Any] {
                                ingestRecording(inner)
                            } else {
                                ingestRecording(item)
                            }
                        }
                    } else {
                        ingestRecording(trackObj)
                    }
                }
                for value in dict.values { walk(value) }
            } else if let array = node as? [Any] {
                for element in array { walk(element) }
            }
        }

        for script in scripts {
            guard let data = script.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            walk(json)
        }
        return ParsedExternalPlaylist(suggestedTitle: playlistTitle, tracks: tracks)
    }

    private static func extractPersonOrGroupName(_ raw: Any?) -> String {
        if let str = raw as? String {
            return decodeHTMLEntities(str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let dict = raw as? [String: Any], let name = dict["name"] as? String {
            return decodeHTMLEntities(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let array = raw as? [Any] {
            let names = array.map { extractPersonOrGroupName($0) }.filter { !$0.isEmpty }
            return names.joined(separator: ", ")
        }
        return ""
    }

    // MARK: Plain Text & CSV Parsing

    static func parseTextLines(_ raw: String) -> ParsedExternalPlaylist {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return ParsedExternalPlaylist(suggestedTitle: nil, tracks: []) }

        // Detect CSV format when first line looks like a header (`Title,Artist` / `歌名,歌手`).
        let firstLower = lines[0].lowercased()
        if lines[0].contains(","),
           (firstLower.contains("title") || firstLower.contains("track") || firstLower.contains("song") || firstLower.contains("歌名"))
            && (firstLower.contains("artist") || firstLower.contains("歌手")) {
            let headers = parseCSVLine(lines[0]).map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            let titleIdx = headers.firstIndex(where: { $0.contains("title") || $0.contains("track") || $0.contains("song") || $0.contains("歌名") }) ?? 0
            let artistIdx = headers.firstIndex(where: { $0.contains("artist") || $0.contains("歌手") }) ?? 1
            let albumIdx = headers.firstIndex(where: { $0.contains("album") || $0.contains("專輯") })
            var tracks: [ImportedTrack] = []
            for row in lines.dropFirst() {
                let cols = parseCSVLine(row)
                guard titleIdx < cols.count else { continue }
                let title = cols[titleIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                let artist = artistIdx < cols.count ? cols[artistIdx].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                let album = albumIdx.flatMap { $0 < cols.count ? cols[$0].trimmingCharacters(in: .whitespacesAndNewlines) : nil }
                guard !title.isEmpty else { continue }
                tracks.append(ImportedTrack(id: tracks.count, title: title, artist: artist, album: album?.isEmpty == true ? nil : album))
            }
            return ParsedExternalPlaylist(suggestedTitle: nil, tracks: tracks)
        }

        // Standard multi-line `Title - Artist` / `Title - Artist - Album` list.
        var tracks: [ImportedTrack] = []
        for rawLine in lines {
            let cleaned = stripLeadingListPrefix(rawLine)
            guard !cleaned.isEmpty else { continue }
            let parts = splitTrackLine(cleaned)
            let title = parts.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = parts.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let album = parts.album?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            tracks.append(ImportedTrack(id: tracks.count, title: title, artist: artist, album: album?.isEmpty == true ? nil : album))
        }
        return ParsedExternalPlaylist(suggestedTitle: nil, tracks: tracks)
    }

    private static func stripLeadingListPrefix(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        // Strip leading bullet (`• `, `- `, `* `).
        for bullet in ["• ", "· ", "- ", "* "] {
            if s.hasPrefix(bullet) {
                s = String(s.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        // Strip leading numbering (`1. `, `01) `, `12、`).
        var idx = s.startIndex
        while idx < s.endIndex, s[idx].isNumber {
            idx = s.index(after: idx)
        }
        if idx > s.startIndex, idx < s.endIndex {
            let punct = s[idx]
            if punct == "." || punct == ")" || punct == "、" || punct == ":" {
                let after = s.index(after: idx)
                let rest = String(s[after...]).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
            }
        }
        return s
    }

    private static func splitTrackLine(_ line: String) -> (title: String, artist: String, album: String?) {
        let delimiters = [" - ", " — ", " – ", " | ", "\t"]
        for delim in delimiters where line.contains(delim) {
            let pieces = line.components(separatedBy: delim)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if pieces.count >= 3 {
                return (pieces[0], pieces[1], pieces[2])
            } else if pieces.count == 2 {
                return (pieces[0], pieces[1], nil)
            }
        }
        return (line, "", nil)
    }

    private static func parseCSVLine(_ line: String) -> [String] {
        var columns: [String] = []
        var current = ""
        var inQuotes = false
        var iterator = line.makeIterator()
        while let ch = iterator.next() {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == ",", !inQuotes {
                columns.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        columns.append(current)
        return columns
    }

    // MARK: HTML Utilities (No Regex)

    private static func extractScriptBody(in html: String, marker: String) -> String? {
        extractAllScriptBodies(in: html, marker: marker).first
    }

    private static func extractAllScriptBodies(in html: String, marker: String) -> [String] {
        var results: [String] = []
        var searchStart = html.startIndex
        while let markerRange = html.range(of: marker, options: .caseInsensitive, range: searchStart..<html.endIndex) {
            guard let openEnd = html.range(of: ">", range: markerRange.upperBound..<html.endIndex),
                  let closeStart = html.range(of: "</script>", options: .caseInsensitive, range: openEnd.upperBound..<html.endIndex) else {
                break
            }
            let body = String(html[openEnd.upperBound..<closeStart.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { results.append(body) }
            searchStart = closeStart.upperBound
        }
        return results
    }

    private static func extractMetaTitle(html: String) -> String? {
        for marker in ["property=\"og:title\"", "name=\"twitter:title\"", "name=\"apple:title\""] {
            guard let markerRange = html.range(of: marker, options: .caseInsensitive),
                  let tagEnd = html.range(of: ">", range: markerRange.upperBound..<html.endIndex) else {
                continue
            }
            let tagSlice = html[markerRange.lowerBound..<tagEnd.lowerBound]
            if let contentRange = tagSlice.range(of: "content=\"", options: .caseInsensitive),
               let quoteEnd = tagSlice[contentRange.upperBound...].firstIndex(of: "\"") {
                let raw = String(tagSlice[contentRange.upperBound..<quoteEnd])
                if let cleaned = cleanTitle(raw) { return cleaned }
            }
        }
        return nil
    }

    private static func cleanTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var text = decodeHTMLEntities(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        for suffix in [" - Apple Music", " on Apple Music", " - playlist by", " | Spotify", " - Spotify"] {
            if let range = text.range(of: suffix, options: .caseInsensitive) {
                text = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text.isEmpty ? nil : text
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}

// MARK: - Official Album Track Matcher (YouTube Music Songs Only — Zero Lossless API Calls)

enum OfficialAlbumTrackMatcher {
    private static let unwantedVariantTerms: [String] = [
        "mv", "m/v", "official video", "music video", "lyric video", "lyrics video",
        "live", "concert", "cover", "remix", "nightcore", "slowed", "sped up",
        "karaoke", "instrumental", "8d", "mashup",
        "翻唱", "現場", "演唱會", "伴奏", "純音樂"
    ]

    /// Resolves the best official studio/album track on YouTube Music for an imported entry.
    /// Deliberately queries ONLY `repository.search(..., filter: .songs)` so external lossless
    /// plugins (e.g. Muzo Data) are never called during batch imports.
    static func match(_ track: ImportedTrack, repository: YTMusicRepository) async -> Song? {
        let baseQuery = track.artist.isEmpty ? track.title : "\(track.title) \(track.artist)"
        let primaryResults = (try? await repository.search(query: baseQuery, filter: .songs)) ?? []
        var candidates = primaryResults.compactMap(\.song)

        if let best = bestMatch(in: candidates, for: track), best.score >= 48 {
            return best.song
        }

        // Secondary pass with album name if first pass didn't find a strong official album match.
        if let album = track.album, !album.isEmpty {
            let albumQuery = "\(track.title) \(track.artist) \(album)"
            let extra = (try? await repository.search(query: albumQuery, filter: .songs)) ?? []
            candidates.append(contentsOf: extra.compactMap(\.song))
        }

        if let best = bestMatch(in: candidates, for: track), best.score >= 28 {
            return best.song
        }
        return nil
    }

    private static func bestMatch(in candidates: [Song], for track: ImportedTrack) -> (song: Song, score: Double)? {
        let wantedTitle = normalize(track.title)
        let wantedArtist = normalize(track.artist)
        let wantedAlbum = track.album.map(normalize) ?? ""
        let rawWantedTitleLower = track.title.lowercased()

        var best: (song: Song, score: Double)?
        var seenIds: Set<String> = []

        for song in candidates {
            guard !song.videoId.isEmpty, seenIds.insert(song.videoId).inserted else { continue }
            var score: Double = 0

            // Prefer official audio/album tracks over music videos.
            if song.isVideo {
                score -= 60
            } else {
                score += 12
            }

            // Penalize MV / Live / Cover / Remix variants unless the imported title asks for them.
            let candTitleLower = song.title.lowercased()
            for term in unwantedVariantTerms {
                if containsWordOrTerm(candTitleLower, term: term), !containsWordOrTerm(rawWantedTitleLower, term: term) {
                    score -= 38
                }
            }

            // Title similarity.
            let candTitle = normalize(song.title)
            if candTitle == wantedTitle {
                score += 46
            } else if !wantedTitle.isEmpty, (candTitle.contains(wantedTitle) || wantedTitle.contains(candTitle)) {
                score += 24
            } else {
                score -= 22
            }

            // Artist similarity.
            let candArtist = normalize(song.artist)
            if !wantedArtist.isEmpty {
                if candArtist == wantedArtist {
                    score += 36
                } else if candArtist.contains(wantedArtist) || wantedArtist.contains(candArtist) {
                    score += 24
                } else {
                    let wantedTokens = Set(wantedArtist.split(separator: " "))
                    let candTokens = Set(candArtist.split(separator: " "))
                    if !wantedTokens.isEmpty && !wantedTokens.isDisjoint(with: candTokens) {
                        score += 14
                    } else {
                        score -= 25
                    }
                }
            }

            // Strong preference for tracks carrying official album metadata (ensures lossless match later).
            if let albumName = song.albumName, !albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                score += 22
                let candAlbum = normalize(albumName)
                if !wantedAlbum.isEmpty, (candAlbum == wantedAlbum || candAlbum.contains(wantedAlbum) || wantedAlbum.contains(candAlbum)) {
                    score += 24
                }
            }

            if best == nil || score > best!.score {
                best = (song, score)
            }
        }
        return best
    }

    private static func normalize(_ raw: String) -> String {
        raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func containsWordOrTerm(_ text: String, term: String) -> Bool {
        guard text.contains(term) else { return false }
        // Multi-character CJK or multi-word terms match directly; short ASCII tokens require boundaries.
        if term.count <= 3, term.unicodeScalars.allSatisfy(\.isASCII) {
            let tokens = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            return tokens.contains(term)
        }
        return true
    }
}

// MARK: - Playlist Export Helper

enum PlaylistExporter {
    static func plainText(songs: [Song], includeAlbum: Bool) -> String {
        songs.map { song in
            let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if includeAlbum, let album = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
                return "\(title) - \(artist) - \(album)"
            }
            return artist.isEmpty ? title : "\(title) - \(artist)"
        }
        .joined(separator: "\n")
    }

    static func csvContent(songs: [Song]) -> String {
        // UTF-8 BOM ensures Excel / Numbers open Traditional Chinese without garbling.
        var lines: [String] = ["\u{FEFF}Title,Artist,Album,Duration,YouTubeURL"]
        lines.reserveCapacity(songs.count + 1)
        for song in songs {
            let url = song.videoId.isEmpty ? "" : "https://music.youtube.com/watch?v=\(song.videoId)"
            let cols = [
                csvEscape(song.title),
                csvEscape(song.artist),
                csvEscape(song.albumName ?? ""),
                csvEscape(song.durationText ?? ""),
                csvEscape(url)
            ]
            lines.append(cols.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    static func writeCSVFile(title: String, songs: [Song]) -> URL? {
        let safeBase = sanitizedFilename(title.isEmpty ? "BitChord-Playlist" : title)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safeBase).csv")
        let content = csvContent(songs: songs)
        guard let data = content.data(using: .utf8) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func csvEscape(_ raw: String) -> String {
        let needsQuotes = raw.contains(",") || raw.contains("\"") || raw.contains("\n") || raw.contains("\r")
        let escaped = raw.replacingOccurrences(of: "\"", with: "\"\"")
        return needsQuotes ? "\"\(escaped)\"" : escaped
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "BitChord-Playlist" : String(cleaned.prefix(64))
    }
}

// MARK: - Import Sheet UI

struct ExternalPlaylistImportSheet: View {
    /// When opened from an owned playlist's `•••` menu, defaults to importing into that playlist.
    var initialTargetPlaylist: UserPlaylist? = nil

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var phase: Phase = .input
    @State private var errorMessage: String?
    @State private var parsedTracks: [ImportedTrack] = []
    @State private var matchedSongs: [Song] = []
    @State private var unmatchedTracks: [ImportedTrack] = []
    @State private var processedCount = 0
    @State private var currentTrackLabel = ""
    @State private var createNewPlaylist: Bool
    @State private var newPlaylistName = ""
    @State private var newPlaylistPrivacy: PlaylistPrivacy = .private
    @State private var selectedTargetPlaylistId: String?
    @State private var saving = false
    @State private var importTask: Task<Void, Never>?

    private enum Phase {
        case input
        case parsing
        case matching
        case review
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var isTC: Bool { LanguageBundle.isTraditionalChinese }

    init(initialTargetPlaylist: UserPlaylist? = nil) {
        self.initialTargetPlaylist = initialTargetPlaylist
        _createNewPlaylist = State(initialValue: initialTargetPlaylist == nil)
        _selectedTargetPlaylistId = State(initialValue: initialTargetPlaylist?.playlistId)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .input:
                    inputView
                case .parsing:
                    parsingView
                case .matching:
                    matchingView
                case .review:
                    reviewView
                }
            }
            .navigationTitle(isTC ? "從連結／文字匯入歌單" : "Import Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) {
                        importTask?.cancel()
                        dismiss()
                    }
                    .disabled(saving)
                }
            }
        }
        .task { await store.loadPlaylistsIfNeeded() }
        .onDisappear { importTask?.cancel() }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .inAppLayoutDirection()
    }

    private var inputView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(
                    isTC
                        ? "支援貼上 Apple Music / Spotify 公開歌單連結，或直接貼上多行「歌名 - 歌手」清單（亦支援 CSV）。系統會優先匹配官方專輯音軌以利後續無損解析。"
                        : "Paste a public Apple Music or Spotify playlist link, or multi-line 'Title - Artist' text (CSV supported). Matching prioritizes official album tracks for lossless compatibility."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)

                HStack {
                    Text(isTC ? "歌單連結或曲目清單" : "Playlist URL or Track List")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        if let clip = UIPasteboard.general.string, !clip.isEmpty {
                            inputText = clip
                            errorMessage = nil
                        }
                    } label: {
                        Label(isTC ? "貼上剪貼簿" : "Paste", systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $inputText)
                        .frame(minHeight: 180)
                        .padding(8)
                        .scrollContentBackground(.hidden)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if inputText.isEmpty {
                        Text(isTC ? "https://open.spotify.com/playlist/...\n或：\n晴天 - 周杰倫\n夜曲 - 周杰倫" : "https://open.spotify.com/playlist/...\nor:\nBlinding Lights - The Weeknd")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                Button {
                    startImport()
                } label: {
                    Text(isTC ? "開始解析並匹配官方音軌" : "Parse & Match Official Tracks")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var parsingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(isTC ? "正在解析歌單曲目…" : "Parsing playlist tracks…")
                .font(.headline)
            Text(isTC ? "從網頁結構化資料讀取曲目名稱與歌手" : "Reading structured track metadata")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var matchingView: some View {
        VStack(spacing: 18) {
            let total = max(parsedTracks.count, 1)
            ProgressView(value: Double(processedCount), total: Double(total))
                .progressViewStyle(.linear)
                .tint(Color.accentColor)
            Text(
                isTC
                    ? "正在匹配官方專輯音軌（\(processedCount) / \(parsedTracks.count)）"
                    : "Matching official album tracks (\(processedCount) / \(parsedTracks.count))"
            )
            .font(.headline)
            Text(
                isTC
                    ? "已成功匹配 \(matchedSongs.count) 首"
                    : "Matched \(matchedSongs.count) tracks"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            if !currentTrackLabel.isEmpty {
                Text(currentTrackLabel)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            Button(L10n.cancel, role: .cancel) {
                importTask?.cancel()
                phase = .input
            }
            .buttonStyle(.bordered)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }

    private var reviewView: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            isTC
                                ? "成功匹配 \(matchedSongs.count) / \(parsedTracks.count) 首"
                                : "Matched \(matchedSongs.count) / \(parsedTracks.count) tracks"
                        )
                        .font(.headline)
                        Text(
                            isTC
                                ? "已過濾 MV／翻唱版本，優先選取官方專輯音軌（未消耗無損額度）"
                                : "Filtered MV/cover uploads and prioritized official album tracks"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section(header: Text(isTC ? "匯入目的地" : "Destination")) {
                Picker(isTC ? "方式" : "Mode", selection: $createNewPlaylist) {
                    Text(isTC ? "建立新歌單" : "Create new playlist").tag(true)
                    if !store.playlists.isEmpty || initialTargetPlaylist != nil {
                        Text(isTC ? "加入現有歌單" : "Add to existing").tag(false)
                    }
                }
                .pickerStyle(.segmented)

                if createNewPlaylist {
                    TextField(L10n.playlistName, text: $newPlaylistName)
                    Picker(L10n.whoCanSeeIt, selection: $newPlaylistPrivacy) {
                        ForEach(PlaylistPrivacy.allCases, id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } else {
                    let available = availableTargetPlaylists
                    Picker(isTC ? "選擇歌單" : "Playlist", selection: $selectedTargetPlaylistId) {
                        ForEach(available) { playlist in
                            Text(playlist.title).tag(Optional(playlist.playlistId))
                        }
                    }
                }
            }

            if !unmatchedTracks.isEmpty {
                Section(header: Text(isTC ? "未匹配項目（\(unmatchedTracks.count) 首）" : "Unmatched (\(unmatchedTracks.count))")) {
                    ForEach(unmatchedTracks.prefix(15)) { track in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.subheadline)
                            if !track.artist.isEmpty {
                                Text(track.artist).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    Task { await commitImport() }
                } label: {
                    HStack {
                        Spacer()
                        if saving {
                            ProgressView().controlSize(.small)
                        }
                        Text(
                            createNewPlaylist
                                ? (isTC ? "建立歌單並匯入 \(matchedSongs.count) 首" : "Create & Import \(matchedSongs.count) Tracks")
                                : (isTC ? "匯入 \(matchedSongs.count) 首至所選歌單" : "Import \(matchedSongs.count) Tracks")
                        )
                        .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(saving || matchedSongs.isEmpty || (createNewPlaylist && newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || (!createNewPlaylist && selectedTargetPlaylist == nil))
            }
        }
    }

    private var availableTargetPlaylists: [UserPlaylist] {
        var list = store.playlists
        if let initialTargetPlaylist, !list.contains(where: { $0.playlistId == initialTargetPlaylist.playlistId }) {
            list.insert(initialTargetPlaylist, at: 0)
        }
        return list
    }

    private var selectedTargetPlaylist: UserPlaylist? {
        guard let id = selectedTargetPlaylistId else { return availableTargetPlaylists.first }
        return availableTargetPlaylists.first(where: { $0.playlistId == id })
    }

    private func startImport() {
        errorMessage = nil
        let raw = inputText
        let repository = model.repository
        phase = .parsing

        importTask?.cancel()
        importTask = Task {
            do {
                let parsed = try await ExternalPlaylistParser.parse(input: raw)
                guard !Task.isCancelled else { return }
                parsedTracks = parsed.tracks
                if newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    newPlaylistName = parsed.suggestedTitle ?? (isTC ? "匯入的歌單" : "Imported Playlist")
                }
                if selectedTargetPlaylistId == nil {
                    selectedTargetPlaylistId = initialTargetPlaylist?.playlistId ?? store.playlists.first?.playlistId
                }
                matchedSongs = []
                unmatchedTracks = []
                processedCount = 0
                phase = .matching

                var found: [Song] = []
                var missed: [ImportedTrack] = []
                var seenVideoIds: Set<String> = []

                // Controlled batch matching (3 concurrent YouTube official-song queries) to stay
                // fast without rate-limiting or blocking MainActor.
                let batchSize = 3
                var idx = 0
                while idx < parsed.tracks.count {
                    guard !Task.isCancelled else { return }
                    let end = min(idx + batchSize, parsed.tracks.count)
                    let slice = Array(parsed.tracks[idx..<end])
                    currentTrackLabel = slice.first.map { $0.artist.isEmpty ? $0.title : "\($0.title) - \($0.artist)" } ?? ""

                    let batchResults = await withTaskGroup(of: (Int, ImportedTrack, Song?).self) { group in
                        for (offset, track) in slice.enumerated() {
                            group.addTask {
                                let matched = await OfficialAlbumTrackMatcher.match(track, repository: repository)
                                return (offset, track, matched)
                            }
                        }
                        var ordered: [(Int, ImportedTrack, Song?)] = []
                        for await result in group { ordered.append(result) }
                        return ordered.sorted { $0.0 < $1.0 }
                    }

                    for (_, track, song) in batchResults {
                        if let song, seenVideoIds.insert(song.videoId).inserted {
                            found.append(song)
                        } else {
                            missed.append(track)
                        }
                    }
                    processedCount = end
                    matchedSongs = found
                    unmatchedTracks = missed
                    idx = end
                }

                guard !Task.isCancelled else { return }
                phase = .review
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .input
            }
        }
    }

    private func commitImport() async {
        guard !matchedSongs.isEmpty else { return }
        saving = true
        defer { saving = false }

        if createNewPlaylist {
            let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
            let firstChunk = Array(matchedSongs.prefix(40))
            await store.createPlaylist(title: name, privacy: newPlaylistPrivacy, songs: firstChunk)
            if matchedSongs.count > 40,
               let created = store.playlists.first(where: { $0.title == name }) {
                let remaining = Array(matchedSongs.dropFirst(40))
                var cursor = 0
                while cursor < remaining.count {
                    let end = min(cursor + 40, remaining.count)
                    _ = await store.addToPlaylist(created, songs: Array(remaining[cursor..<end]))
                    cursor = end
                }
            }
            store.notify(
                isTC ? "已建立歌單並匯入 \(matchedSongs.count) 首歌曲" : "Imported \(matchedSongs.count) tracks into \(name)",
                AppSymbol.check
            )
        } else if let target = selectedTargetPlaylist {
            var cursor = 0
            while cursor < matchedSongs.count {
                let end = min(cursor + 40, matchedSongs.count)
                _ = await store.addToPlaylist(target, songs: Array(matchedSongs[cursor..<end]))
                cursor = end
            }
            store.notify(
                isTC ? "已匯入 \(matchedSongs.count) 首歌曲至「\(target.title)」" : "Imported \(matchedSongs.count) tracks into \(target.title)",
                AppSymbol.check
            )
        }
        dismiss()
    }
}

// MARK: - Playlist Export Sheet UI

struct PlaylistExportSheet: View {
    let item: BrowseItem
    let initialSongs: [Song]

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var songs: [Song] = []
    @State private var loading = true
    @State private var includeAlbum = false
    @State private var copied = false
    @State private var csvURL: URL?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var isTC: Bool { LanguageBundle.isTraditionalChinese }
    private var formattedText: String { PlaylistExporter.plainText(songs: songs, includeAlbum: includeAlbum) }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(isTC ? "正在準備歌單清單…" : "Preparing track list…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if songs.isEmpty {
                    Text(L10n.noTracksHere)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Form {
                        Section {
                            HStack {
                                Text(item.title).font(.headline)
                                Spacer()
                                Text(isTC ? "共 \(songs.count) 首" : "\(songs.count) tracks")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Toggle(isTC ? "文字匯出包含專輯名稱" : "Include album name in text", isOn: $includeAlbum)
                        }

                        Section(header: Text(isTC ? "匯出與分享" : "Export & Share")) {
                            ShareLink(item: formattedText, subject: Text(item.title)) {
                                Label(isTC ? "分享文字清單（歌名 - 歌手）" : "Share Text List (Title - Artist)", systemImage: "square.and.arrow.up")
                            }
                            if let csvURL {
                                ShareLink(item: csvURL, subject: Text(item.title)) {
                                    Label(isTC ? "匯出 .csv 檔案" : "Export .csv File", systemImage: "tablecells")
                                }
                            }
                            Button {
                                UIPasteboard.general.string = formattedText
                                Haptics.shared.play(.select)
                                copied = true
                            } label: {
                                Label(
                                    copied ? (isTC ? "已複製到剪貼簿" : "Copied to Clipboard") : (isTC ? "複製清單文字" : "Copy Text List"),
                                    systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc"
                                )
                            }
                        }

                        Section(header: Text(isTC ? "預覽（前 15 首）" : "Preview (First 15)")) {
                            ForEach(Array(songs.prefix(15).enumerated()), id: \.offset) { _, song in
                                Text(PlaylistExporter.plainText(songs: [song], includeAlbum: includeAlbum))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(isTC ? "匯出歌單清單" : "Export Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.done) { dismiss() }
                }
            }
        }
        .task {
            let loaded: [Song]
            if !initialSongs.isEmpty {
                loaded = initialSongs
            } else {
                switch await store.songs(for: item, known: initialSongs) {
                case .success(let tracks): loaded = tracks
                default: loaded = []
                }
            }
            songs = loaded
            csvURL = loaded.isEmpty ? nil : PlaylistExporter.writeCSVFile(title: item.title, songs: loaded)
            loading = false
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .inAppLayoutDirection()
    }
}
