import BitChordCore
import Sources
import SwiftUI

/// Interactive sheet letting the user inspect candidate lossless/Hi-Res recordings across all
/// enabled lossless sources, refine the search query manually, switch seamlessly at the current
/// playback position, and persist the chosen version for future plays.
struct LosslessVersionPickerSheet: View {
    let song: Song
    let isCurrentSong: Bool
    var onChanged: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var query: String
    @State private var candidates: [LosslessCandidate] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var switchingId: String?
    @State private var errorMessage: String?
    @State private var resolvedSpecs: [String: String] = [:]
    @State private var probedStreams: [String: ResolvedStream] = [:]
    @State private var savedMapping: ManualLosslessMapping?
    @State private var activeTrack: ActiveLosslessTrack?
    @State private var searchTask: Task<Void, Never>?
    @State private var probeTask: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    private var isTC: Bool { LanguageBundle.isTraditionalChinese }

    init(song: Song, isCurrentSong: Bool, onChanged: (() -> Void)? = nil) {
        self.song = song
        self.isCurrentSong = isCurrentSong
        self.onChanged = onChanged
        let initialTitle: String = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialArtist: String = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialQuery: String = initialArtist.isEmpty ? initialTitle : "\(initialTitle) \(initialArtist)"
        _query = State(initialValue: initialQuery)
        _savedMapping = State(initialValue: ManualLosslessMappingStore.shared.mapping(for: song.videoId))
        _activeTrack = State(initialValue: ManualLosslessMappingStore.shared.activeTrack(for: song.videoId))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            searchBar
            if let errorMessage {
                errorBanner(errorMessage)
            }
            contentArea
            if savedMapping != nil {
                Divider()
                restoreAutoBar
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: song.videoId) {
            savedMapping = ManualLosslessMappingStore.shared.mapping(for: song.videoId)
            activeTrack = ManualLosslessMappingStore.shared.activeTrack(for: song.videoId)
            runSearch(isInitial: true)
        }
        .onDisappear {
            searchTask?.cancel()
            probeTask?.cancel()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.losslessVersionPicker")
        .inAppLayoutDirection()
    }

    // MARK: - Subviews

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isTC ? "切換無損版本" : "Switch lossless version")
                    .font(.title3.bold())
                Text("\(song.title) · \(song.artist)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(L10n.done) { dismiss() }
                .font(.body.weight(.semibold))
                .accessibilityIdentifier("losslessPicker.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(
                isTC ? "輸入歌名或英文／拼音歌手重新搜尋" : "Edit title or artist to search again",
                text: $query
            )
            .focused($fieldFocused)
            .submitLabel(.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit {
                fieldFocused = false
                runSearch(isInitial: false)
            }
            .accessibilityIdentifier("losslessPicker.searchField")
            if !query.isEmpty {
                Button {
                    query = ""
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.clear)
            }
            Button {
                fieldFocused = false
                Haptics.shared.play(.tap)
                runSearch(isInitial: false)
            } label: {
                Text(isTC ? "搜尋" : "Search")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("losslessPicker.searchButton")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.14)))
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var contentArea: some View {
        if isSearching && candidates.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text(isTC ? "正在搜尋各無損外掛來源…" : "Searching lossless sources…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = false }
        } else if candidates.isEmpty && hasSearched {
            VStack(spacing: 10) {
                Image(systemName: "waveform.slash")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                Text(isTC ? "找不到符合的無損候選版本" : "No lossless candidates found")
                    .font(.headline)
                Text(isTC ? "建議嘗試修改上方關鍵字（例如改用英文／拼音歌手名或移除副標）後重新搜尋。"
                          : "Try editing the query above (for example using the English/romanized artist name) and search again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = false }
        } else {
            List {
                if let pinned = savedMapping,
                   !candidates.contains(where: { $0.sourceConfigId == pinned.sourceConfigId && $0.trackId == pinned.trackId }) {
                    pinnedSummaryRow(pinned)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                }
                if isSearching {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(isTC ? "正在更新候選清單…" : "Updating candidates…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                    .listRowSeparator(.hidden)
                }
                ForEach(candidates) { candidate in
                    let isSelected: Bool = isCandidateActive(candidate)
                    let isSwitching: Bool = switchingId == candidate.id
                    let specText: String = resolvedSpecs[candidate.id] ?? candidate.qualityLabel
                    LosslessCandidateRow(
                        candidate: candidate,
                        specLabel: specText,
                        isActive: isSelected,
                        isSwitching: isSwitching,
                        isDisabled: switchingId != nil && !isSwitching
                    ) {
                        fieldFocused = false
                        selectCandidate(candidate)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 16))
                    .listRowSeparatorTint(.primary.opacity(0.08))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private func pinnedSummaryRow(_ mapping: ManualLosslessMapping) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                Text(isTC ? "目前永久記憶的版本" : "Currently pinned version")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Text("\(mapping.title) — \(mapping.artist)")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            HStack(spacing: 6) {
                if let label = mapping.formatLabel, !label.isEmpty {
                    Text(label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text("· \(mapping.sourceDisplayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.10)))
    }

    private var restoreAutoBar: some View {
        Button {
            Haptics.shared.play(.select)
            restoreAutomatic()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                Text(isTC ? "恢復自動配對" : "Restore automatic matching")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(Color.red)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .disabled(switchingId != nil)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .accessibilityIdentifier("losslessPicker.restoreAuto")
    }

    // MARK: - Actions

    private func isCandidateActive(_ candidate: LosslessCandidate) -> Bool {
        if let active = activeTrack,
           active.sourceConfigId == candidate.sourceConfigId,
           active.trackId == candidate.trackId {
            return true
        }
        if let pinned = savedMapping,
           pinned.sourceConfigId == candidate.sourceConfigId,
           pinned.trackId == candidate.trackId {
            if !isCurrentSong { return true }
            if player.currentStream?.sourceConfigId == pinned.sourceConfigId { return true }
            if player.qualityUpgrade?.isUpgrading == false, case .upgraded? = player.qualityUpgrade?.phase { return true }
        }
        return false
    }

    private func runSearch(isInitial: Bool) {
        let trimmed: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        probeTask?.cancel()
        errorMessage = nil
        isSearching = true
        let resolver = model.sourceResolver
        let target: TrackMatcher.Target? = isInitial ? TrackMatcher.targetOf(song) : nil
        searchTask = Task {
            let found: [LosslessCandidate] = await resolver.searchLosslessCandidates(
                query: trimmed,
                target: target,
                limit: 10
            )
            guard !Task.isCancelled else { return }
            candidates = found
            hasSearched = true
            isSearching = false
            startProbingFormats(for: found)
        }
    }

    /// Gently probes `/stream/{id}` for the visible candidates (max 2 concurrent) to refine row
    /// labels from `FLAC` / `Hi-Res FLAC` into exact specs like `24-bit / 96kHz FLAC`, and keeps
    /// resolved streams ready so tapping a probed candidate switches immediately.
    private func startProbingFormats(for list: [LosslessCandidate]) {
        probeTask?.cancel()
        guard !list.isEmpty else { return }
        let resolver = model.sourceResolver
        let snapshot: [LosslessCandidate] = list
        probeTask = Task {
            var index = 0
            while index < snapshot.count, !Task.isCancelled {
                let end: Int = min(index + 2, snapshot.count)
                let slice: [LosslessCandidate] = Array(snapshot[index..<end])
                index = end
                await withTaskGroup(of: (String, ResolvedStream?).self) { group in
                    for item in slice {
                        let cid: String = item.id
                        let configId: String = item.sourceConfigId
                        let trackId: String = item.trackId
                        group.addTask {
                            let stream: ResolvedStream? = await resolver.resolveSpecificTrack(
                                configId: configId,
                                trackId: trackId,
                                videoId: nil
                            )
                            return (cid, stream)
                        }
                    }
                    for await (cid, stream) in group {
                        guard !Task.isCancelled, let stream else { continue }
                        probedStreams[cid] = stream
                        resolvedSpecs[cid] = LosslessCandidate.formatSpecLabel(from: stream.format)
                    }
                }
            }
        }
    }

    private func selectCandidate(_ candidate: LosslessCandidate) {
        guard switchingId == nil else { return }
        errorMessage = nil
        switchingId = candidate.id
        Haptics.shared.play(.tap)
        let resolver = model.sourceResolver
        let targetSong: Song = song
        let cachedStream: ResolvedStream? = probedStreams[candidate.id]
        Task {
            let stream: ResolvedStream?
            if let cachedStream {
                stream = cachedStream
            } else {
                stream = await resolver.resolveSpecificTrack(
                    configId: candidate.sourceConfigId,
                    trackId: candidate.trackId,
                    videoId: targetSong.videoId
                )
            }
            guard !Task.isCancelled else { return }
            guard let resolved = stream else {
                switchingId = nil
                Haptics.shared.play(.toggleOff)
                errorMessage = isTC
                    ? "無法取得此版本的串流，請嘗試其他候選版本。"
                    : "Could not load a stream for this version. Please try another candidate."
                return
            }
            if let upgrades = player.qualityUpgrades {
                upgrades.applyManualLosslessStream(resolved, for: targetSong, selected: candidate)
            } else {
                let mapping = ManualLosslessMapping(
                    videoId: targetSong.videoId,
                    sourceConfigId: candidate.sourceConfigId,
                    sourceDisplayName: candidate.sourceDisplayName,
                    trackId: candidate.trackId,
                    title: candidate.title,
                    artist: candidate.artist,
                    albumName: candidate.albumName,
                    durationText: candidate.durationText,
                    formatLabel: LosslessCandidate.formatSpecLabel(from: resolved.format)
                )
                ManualLosslessMappingStore.shared.set(mapping)
                ManualLosslessMappingStore.shared.recordActive(
                    videoId: targetSong.videoId,
                    sourceConfigId: candidate.sourceConfigId,
                    trackId: candidate.trackId
                )
            }
            savedMapping = ManualLosslessMappingStore.shared.mapping(for: targetSong.videoId)
            activeTrack = ActiveLosslessTrack(sourceConfigId: candidate.sourceConfigId, trackId: candidate.trackId)
            onChanged?()
            Haptics.shared.play(.select)
            let msg: String = isCurrentSong
                ? (isTC ? "已切換並記住無損版本" : "Switched and remembered lossless version")
                : (isTC ? "已為此歌曲指定無損版本" : "Pinned lossless version for this song")
            player.notice = QueueNotice(message: msg, symbol: "hifispeaker.fill")
            switchingId = nil
            dismiss()
        }
    }

    private func restoreAutomatic() {
        let targetSong: Song = song
        if let upgrades = player.qualityUpgrades {
            upgrades.restoreAutomaticLossless(for: targetSong)
        } else {
            ManualLosslessMappingStore.shared.remove(for: targetSong.videoId)
            ManualLosslessMappingStore.shared.clearActive(videoId: targetSong.videoId)
        }
        savedMapping = nil
        activeTrack = nil
        onChanged?()
        let msg: String = isTC ? "已恢復自動無損配對" : "Restored automatic lossless matching"
        player.notice = QueueNotice(message: msg, symbol: "arrow.counterclockwise")
        dismiss()
    }
}

private struct LosslessCandidateRow: View {
    let candidate: LosslessCandidate
    let specLabel: String
    let isActive: Bool
    let isSwitching: Bool
    let isDisabled: Bool
    let action: () -> Void

    private var subtitleLine: String {
        if let album = candidate.albumName, !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(candidate.artist) · \(album)"
        }
        return candidate.artist
    }

    private var isHiResSpec: Bool {
        let upper: String = specLabel.uppercased()
        return upper.contains("HI-RES") || upper.contains("24-BIT") || upper.contains("32-BIT") || upper.contains("ATMOS")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ArtworkImage(candidate.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: 8)
                    .artworkFrame(52, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(candidate.title)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if candidate.isExplicit {
                            Image(systemName: "e.square.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(subtitleLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let duration = candidate.durationText, !duration.isEmpty {
                            Text(duration)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(specLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isHiResSpec ? Color.orange : Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill((isHiResSpec ? Color.orange : Color.accentColor).opacity(0.14))
                            )
                            .lineLimit(1)
                        Text(candidate.sourceDisplayName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    if isSwitching {
                        ProgressView().controlSize(.small)
                    } else if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .frame(width: 28, height: 28)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
