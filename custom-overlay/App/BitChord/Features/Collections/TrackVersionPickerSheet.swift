import BitChordCore
import InnerTube
import PlaybackPolicy
import SwiftUI
import Theming

/// Classification of a YouTube Music candidate for the Track Version Switcher sheet.
enum TrackVersionKind: Int, Comparable, Hashable, Sendable {
    /// Official studio / album audio track (pinned first to maximize lossless addon matching).
    case officialStudio = 0
    case officialMV = 1
    case live = 2
    case alternate = 3

    static func < (lhs: TrackVersionKind, rhs: TrackVersionKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    @MainActor
    var badgeTitle: String {
        let isTC = LanguageBundle.isTraditionalChinese
        switch self {
        case .officialStudio: return isTC ? "官方純音訊專輯版" : "Official Studio Audio"
        case .officialMV: return "Official MV"
        case .live: return isTC ? "Live 現場版" : "Live"
        case .alternate: return isTC ? "其他版本" : "Alternate"
        }
    }

    var badgeColor: Color {
        switch self {
        case .officialStudio: return .green
        case .officialMV: return .blue
        case .live: return .orange
        case .alternate: return .secondary
        }
    }
}

struct TrackVersionCandidate: Identifiable, Hashable, Sendable {
    let song: Song
    let kind: TrackVersionKind
    let relevanceScore: Int

    var id: String { song.videoId }
}

/// Searches YouTube Music for studio, MV, Live, and alternate editions of a playing track
/// using pure string parsing (no regex compilation).
enum TrackVersionSearcher {
    private static let liveMarkers = [
        "live", "現場", "现场", "演唱會", "演唱会", "concert", "unplugged",
        "live session", "tiny desk", "in studio", "first take", "音樂會", "音乐会",
    ]
    private static let mvMarkers = [
        "official mv", "official m/v", "official video", "music video", "official music video",
        "官方mv", "官方完整版mv", "完整版mv", "lyric video", "歌詞版", "歌词版", "(mv)", "[mv]",
    ]
    private static let alternateMarkers = [
        "cover", "翻唱", "remix", "karaoke", "伴奏", "instrumental", "ktv",
        "slowed", "sped up", "nightcore", "8d", "piano ver", "guitar ver",
        "acoustic ver", "鋼琴版", "吉他版", "純音樂", "纯音乐",
    ]

    /// Strips noisy parenthetical/bracket edition tags so the search returns all editions
    /// (studio album track, MV, Live) rather than locking onto only the current edition's tag.
    static func cleanedBaseTitle(_ title: String) -> String {
        var result = ""
        var depth = 0
        let openChars: Set<Character> = ["(", "[", "【", "（", "《"]
        let closeChars: Set<Character> = [")", "]", "】", "）", "》"]
        var segment = ""
        for ch in title {
            if openChars.contains(ch) {
                if depth == 0 {
                    segment = ""
                } else {
                    segment.append(ch)
                }
                depth += 1
            } else if closeChars.contains(ch) {
                if depth > 0 {
                    depth -= 1
                    if depth == 0 {
                        let lower = segment.lowercased()
                        let isNoise = liveMarkers.contains(where: { lower.contains($0) })
                            || mvMarkers.contains(where: { lower.contains($0) })
                            || alternateMarkers.contains(where: { lower.contains($0) })
                            || lower.contains("mv") || lower.contains("hd") || lower.contains("4k")
                            || lower.contains("official") || lower.contains("audio")
                        if !isNoise && !segment.trimmingCharacters(in: .whitespaces).isEmpty {
                            result.append(" (\(segment))")
                        }
                        segment = ""
                    } else {
                        segment.append(ch)
                    }
                }
            } else if depth > 0 {
                segment.append(ch)
            } else {
                result.append(ch)
            }
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    static func classify(_ candidate: Song, fromSongsTab: Bool) -> TrackVersionKind {
        let lowerTitle = candidate.title.lowercased()
        let lowerAlbum = (candidate.albumName ?? "").lowercased()
        if liveMarkers.contains(where: { lowerTitle.contains($0) || lowerAlbum.contains($0) }) {
            return .live
        }
        if alternateMarkers.contains(where: { lowerTitle.contains($0) }) {
            return .alternate
        }
        if candidate.isVideo || !fromSongsTab || mvMarkers.contains(where: { lowerTitle.contains($0) }) {
            return .officialMV
        }
        return .officialStudio
    }

    static func search(for song: Song, repository: YTMusicRepository) async -> [TrackVersionCandidate] {
        let baseTitle = cleanedBaseTitle(song.title)
        let primaryArtist = song.primaryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = primaryArtist.isEmpty ? baseTitle : "\(baseTitle) \(primaryArtist)"
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        async let songHits = (try? repository.search(query: query, filter: .songs)) ?? []
        async let videoHits = (try? repository.search(query: query, filter: .videos)) ?? []
        let (songsRes, videosRes) = await (songHits, videoHits)

        let targetTitleNorm = baseTitle.lowercased()
        let targetArtistNorm = primaryArtist.lowercased()
        let targetSec = song.durationMillis / 1_000

        var byVideoId: [String: TrackVersionCandidate] = [:]
        func ingest(_ raw: Song, fromSongsTab: Bool) {
            guard !raw.videoId.isEmpty else { return }
            if byVideoId[raw.videoId] != nil { return }
            let kind = classify(raw, fromSongsTab: fromSongsTab)
            var score = 0
            let candTitle = cleanedBaseTitle(raw.title).lowercased()
            let candArtist = raw.artist.lowercased()
            if candTitle == targetTitleNorm {
                score += 60
            } else if candTitle.contains(targetTitleNorm) || targetTitleNorm.contains(candTitle) {
                score += 35
            }
            if !targetArtistNorm.isEmpty && (candArtist.contains(targetArtistNorm) || targetArtistNorm.contains(candArtist)) {
                score += 40
            }
            if fromSongsTab, let album = raw.albumName, !album.isEmpty {
                score += 18
            }
            let candSec = raw.durationMillis / 1_000
            if targetSec > 0, candSec > 0 {
                let diff = abs(targetSec - candSec)
                if diff <= 12 { score += 15 }
                else if diff <= 35 { score += 6 }
            }
            byVideoId[raw.videoId] = TrackVersionCandidate(song: raw, kind: kind, relevanceScore: score)
        }

        for result in songsRes {
            if let s = result.song { ingest(s, fromSongsTab: true) }
        }
        for result in videosRes {
            if let s = result.song { ingest(s, fromSongsTab: false) }
        }

        return byVideoId.values.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
            if lhs.relevanceScore != rhs.relevanceScore { return lhs.relevanceScore > rhs.relevanceScore }
            return lhs.song.title < rhs.song.title
        }
    }
}

/// Half-screen sheet opened from the full-screen player's `•••` menu ("切換音軌版本") to pick
/// between the Official Studio Audio album version, Official MV, Live, and alternate editions.
struct TrackVersionPickerSheet: View {
    let song: Song
    let onPicked: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var loading = true
    @State private var candidates: [TrackVersionCandidate] = []
    @State private var continuePosition = true
    @State private var syncPlaylist = true
    @State private var sourcePlaylist: UserPlaylist?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var isTC: Bool { LanguageBundle.isTraditionalChinese }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                controlsHeader
                Divider()
                content
            }
            .navigationTitle(isTC ? "切換音軌版本" : "Switch Track Version")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.cancel) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: song.videoId) {
            await resolveSourcePlaylist()
            loading = true
            candidates = await TrackVersionSearcher.search(for: song, repository: model.repository)
            loading = false
        }
    }

    private var controlsHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 6, preserveAspectRatio: true)
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Picker(isTC ? "播放起點" : "Start Position", selection: $continuePosition) {
                Text(isTC ? "接續目前秒數" : "Continue position").tag(true)
                Text(isTC ? "從頭播放" : "Start from 0:00").tag(false)
            }
            .pickerStyle(.segmented)

            if let playlist = sourcePlaylist {
                Toggle(isOn: $syncPlaylist) {
                    Text(
                        isTC
                            ? "同步替換歌單「\(playlist.title)」中的舊版本"
                            : "Also replace in playlist \"\(playlist.title)\""
                    )
                    .font(.caption.weight(.medium))
                }
                .tint(Color.accentColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            VStack(spacing: 12) {
                ProgressView()
                Text(isTC ? "正在檢索同曲其他版本…" : "Searching track editions…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if candidates.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "music.note.list")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(isTC ? "找不到其他版本" : "No other versions found")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(candidates) { candidate in
                    candidateRow(candidate)
                }
            }
            .listStyle(.plain)
        }
    }

    private func candidateRow(_ candidate: TrackVersionCandidate) -> some View {
        let isCurrent = candidate.song.videoId == song.videoId
        return Button {
            select(candidate)
        } label: {
            HStack(spacing: 12) {
                ArtworkImage(song: candidate.song, pixels: ArtworkSize.row, cornerRadius: 7, preserveAspectRatio: true)
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(candidate.kind.badgeTitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(candidate.kind.badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(candidate.kind.badgeColor.opacity(0.14), in: Capsule())
                        if isCurrent {
                            Text(isTC ? "目前播放" : "Playing")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                    Text(candidate.song.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(2)
                    Text(subtitle(for: candidate.song))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let duration = candidate.song.durationText, !duration.isEmpty {
                    Text(duration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
        .opacity(isCurrent ? 0.65 : 1)
    }

    private func subtitle(for item: Song) -> String {
        let parts = [item.artist, item.albumName].compactMap { value -> String? in
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return v
        }
        return parts.joined(separator: " · ")
    }

    private func resolveSourcePlaylist() async {
        guard store.service.isSignedIn else { return }
        if store.playlists.isEmpty {
            await store.loadPlaylistsIfNeeded()
        }
        if let sourceId = song.playbackSourceId, let editable = store.editablePlaylist(sourceId) {
            sourcePlaylist = editable
            return
        }
        if let playingSource = player.playingFromSource, let id = playingSource.id,
           let editable = store.editablePlaylist(id) {
            sourcePlaylist = editable
        }
    }

    private func select(_ candidate: TrackVersionCandidate) {
        Haptics.shared.play(.select)
        let targetMs: Int64
        if continuePosition {
            let currentMs = Int64(max(player.position, 0) * 1_000)
            let newDurationMs = Int64(candidate.song.durationMillis)
            if newDurationMs > 2_000 {
                targetMs = min(currentMs, newDurationMs - 1_000)
            } else {
                targetMs = currentMs
            }
        } else {
            targetMs = 0
        }

        let oldSong = song
        let replacement = candidate.song
        let playlistToSync = syncPlaylist ? sourcePlaylist : nil

        player.switchToTrackVersion(replacement, atMs: targetMs)

        if let playlist = playlistToSync {
            let storeRef = store
            let playerRef = player
            let isTC = self.isTC
            Task { @MainActor in
                let replaced = await storeRef.replaceTrackInPlaylist(
                    playlist: playlist,
                    oldSong: oldSong,
                    newSong: replacement
                )
                if replaced {
                    playerRef.notice = QueueNotice(
                        message: isTC
                            ? "已切換版本並更新歌單「\(playlist.title)」"
                            : "Switched version & updated \"\(playlist.title)\"",
                        symbol: AppSymbol.check
                    )
                }
            }
        }

        dismiss()
        onPicked()
    }
}
