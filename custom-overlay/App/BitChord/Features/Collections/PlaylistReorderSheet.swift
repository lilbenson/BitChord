// Playlist Edit sheet, modelled on Apple Music's playlist editor: the name at the top, one row
// per track with a selection circle on the left and the drag handle on the right, a trash button
// bottom-left for the selected tracks and a + bottom-right to add songs. Description and
// visibility are deliberately not edited here (no store API for them).
//
// Only the account's own playlists get here (the menu row is gated on ownership). Rename and the
// drag reorder are committed by the ✓; ✕ discards both. Multi-select delete and adding songs
// apply at once, as they do everywhere else in the app. The reorder is persisted by
// CollectionsStore.commitPlaylistOrder; adding goes through addToPlaylist, which refuses
// duplicates.

import AVFoundation
import BitChordCore
import InnerTube
import Observation
import Sources
import SwiftUI

struct PlaylistReorderSheet: View {
    let item: BrowseItem
    var focusSong: Song? = nil

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ReorderTrack] = []
    /// The rows in the order YouTube holds them, for the reorder commit's diff.
    @State private var serverRows: [ReorderTrack] = []
    @State private var selected: Set<String> = []
    @State private var focusedRowId: String?
    @State private var focusScrollNonce = 0
    @State private var didApplyInitialFocus = false
    @State private var name = ""
    @State private var nameLoaded = false
    @State private var showingAddSongs = false
    @State private var showingCoverPicker = false
    @State private var deleting = false
    @State private var committing = false

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var page: DetailPage? { store.page(item.browseId) }
    private var storeSongs: [Song] { page?.songs.value ?? [] }
    private var isLoading: Bool { page?.songs.isLoading ?? true }
    /// The account's own playlist, when it is one: rename, delete, reorder and add all need it.
    private var ownedPlaylist: UserPlaylist? {
        store.service.isSignedIn ? store.editablePlaylist(item.browseId) : nil
    }
    private var canMove: Bool { ownedPlaylist != nil && rows.count >= 2 && !committing }
    private var selectedRows: [ReorderTrack] { rows.filter { selected.contains($0.id) } }
    private var canDeleteSelected: Bool {
        ownedPlaylist != nil && !deleting && !committing
            && selectedRows.contains { !($0.song.setVideoId ?? "").isEmpty }
    }
    private var orderChanged: Bool { rows.map(\.id) != serverRows.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            header
            Divider()
            content
            if canMove, let focusedIndex = focusedRowIndex {
                Divider()
                focusedMoveBar(index: focusedIndex)
            }
            Divider()
            bottomBar
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: item.browseId) {
            syncFromStore()
            syncName()
            if store.page(item.browseId)?.songs.value == nil {
                await store.openPage(item.browseId, seed: item, type: .playlist)
            }
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(item.browseId)
            syncFromStore()
            syncName()
        }
        .onChange(of: storeSongs.map(\.id)) { _, _ in
            syncFromStore()
        }
        .sheet(isPresented: $showingAddSongs) {
            AddSongsSheet(item: item, ownedPlaylist: ownedPlaylist,
                          suggested: page?.suggestedSongs ?? [],
                          existingVideoIds: Set(rows.map(\.song.videoId)),
                          seedSongs: rows.map(\.song))
        }
        .playlistCoverPicker(
            playlistId: item.browseId,
            isPresented: $showingCoverPicker,
            onSaved: {
                let message = LanguageBundle.isTraditionalChinese ? "已更新歌單封面" : "Playlist cover updated"
                store.notify(message, "photo")
            },
            onRemoved: {
                let message = LanguageBundle.isTraditionalChinese ? "已恢復預設封面" : "Default cover restored"
                store.notify(message, "arrow.uturn.backward")
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistEdit")
        .inAppLayoutDirection()
    }

    // MARK: - Chrome

    /// ✕ on the left, the red ✓ on the right, as in Apple Music. The ✓ commits the rename and
    /// any reorder; ✕ discards both.
    private var topBar: some View {
        HStack {
            Button {
                Haptics.shared.play(.tap)
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .disabled(committing)
            .accessibilityLabel(L10n.cancel)
            .accessibilityIdentifier("playlistEdit.close")
            Spacer()
            Button {
                Haptics.shared.play(.tap)
                commit()
            } label: {
                if committing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                } else {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.red))
                }
            }
            .buttonStyle(.plain)
            .disabled(committing)
            .accessibilityLabel(L10n.done)
            .accessibilityIdentifier("playlistEdit.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    private var header: some View {
        let canEditCover: Bool = CustomPlaylistCoverStore.canCustomize(browseId: item.browseId)
        return VStack(spacing: 8) {
            if canEditCover {
                Button {
                    Haptics.shared.play(.tap)
                    showingCoverPicker = true
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        PlaylistCoverImage(
                            playlistId: item.browseId,
                            fallback: page?.thumbnailUrl ?? item.thumbnailUrl,
                            pixels: ArtworkSize.card,
                            cornerRadius: AppTheme.artCorner
                        )
                        .artworkFrame(84, cornerRadius: AppTheme.artCorner)
                        Image(systemName: "camera.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.black.opacity(0.68)))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
                            .offset(x: 4, y: 4)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playlistEdit.changeCoverArtwork")
                Button {
                    Haptics.shared.play(.tap)
                    showingCoverPicker = true
                } label: {
                    Text(LanguageBundle.isTraditionalChinese ? "變更封面圖片" : "Change cover image")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playlistEdit.changeCover")
            } else {
                ArtworkImage(page?.thumbnailUrl ?? item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: AppTheme.artCorner)
                    .artworkFrame(72, cornerRadius: AppTheme.artCorner)
            }
            if ownedPlaylist != nil {
                TextField(item.title, text: $name)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .submitLabel(.done)
                    .onSubmit { commitRename() }
                    .accessibilityIdentifier("playlistEdit.name")
            } else {
                Text(item.title.isEmpty ? (page?.title ?? "") : item.title)
                    .font(.title3.bold())
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: 6) {
                Text(rows.isEmpty ? item.subtitle : L10n.songCountPlural(rows.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if isLoading {
                    ProgressView().controlSize(.mini)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    /// Trash bottom-left (deletes the selected tracks), + bottom-right (add songs).
    private var bottomBar: some View {
        HStack {
            Button {
                deleteSelected()
            } label: {
                Image(systemName: "trash")
                    .font(.title3)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .disabled(!canDeleteSelected)
            .opacity(canDeleteSelected ? 1 : 0.35)
            .accessibilityLabel("Delete selected songs")
            .accessibilityIdentifier("playlistEdit.deleteSelected")
            Spacer()
            if !selected.isEmpty {
                Text("\(selected.count) selected")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Haptics.shared.play(.tap)
                showingAddSongs = true
            } label: {
                Image(systemName: "plus")
                    .font(.title3.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .disabled(ownedPlaylist == nil || committing)
            .opacity(ownedPlaylist == nil ? 0.35 : 1)
            .accessibilityLabel("Add songs")
            .accessibilityIdentifier("playlistEdit.addSongs")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - Tracks

    @ViewBuilder
    private var content: some View {
        if isLoading && rows.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if case .error(let message) = page?.songs, rows.isEmpty {
            MessageState(message: message)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            MessageState(message: L10n.noTracksHere)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(rows) { row in
                        let isFocused: Bool = focusedRowId == row.id
                        EditTrackRow(
                            song: row.song,
                            isSelected: selected.contains(row.id),
                            isFocused: isFocused
                        ) {
                            toggleSelection(row.id)
                            focusedRowId = row.id
                        }
                        .id(row.id)
                        .listRowBackground(isFocused ? Color.accentColor.opacity(0.16) : Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 12))
                        .listRowSeparatorTint(.primary.opacity(0.08))
                        .deleteDisabled(true)
                        .moveDisabled(!canMove)
                    }
                    .onMove { offsets, destination in
                        guard canMove else { return }
                        Haptics.shared.play(.select)
                        rows.move(fromOffsets: offsets, toOffset: destination)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, canMove ? .constant(.active) : .constant(.inactive))
                .accessibilityIdentifier("playlistEdit.list")
                .onChange(of: focusScrollNonce) { _, _ in
                    guard let targetId = focusedRowId else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(80))
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(targetId, anchor: .center)
                        }
                    }
                }
                .onAppear {
                    guard let targetId = focusedRowId else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(120))
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(targetId, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var focusedRowIndex: Int? {
        guard let focusedRowId else { return nil }
        return rows.firstIndex(where: { $0.id == focusedRowId })
    }

    private func focusedMoveBar(index: Int) -> some View {
        let track: ReorderTrack = rows[index]
        let isTC: Bool = LanguageBundle.isTraditionalChinese
        let canMoveUp: Bool = index > 0
        let canMoveDown: Bool = index < rows.count - 1
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(track.song.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(isTC ? "目前第 \(index + 1) / \(rows.count) 首（也可直接拖曳右側把手）"
                          : "Position \(index + 1) of \(rows.count) (or drag handle)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                moveFocusedRow(from: index, by: -1)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up")
                        .font(.caption.weight(.bold))
                    Text(isTC ? "上移" : "Up")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.primary.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .disabled(!canMoveUp)
            .opacity(canMoveUp ? 1 : 0.35)
            .accessibilityIdentifier("playlistEdit.moveUp")
            Button {
                moveFocusedRow(from: index, by: 1)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.caption.weight(.bold))
                    Text(isTC ? "下移" : "Down")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.primary.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .disabled(!canMoveDown)
            .opacity(canMoveDown ? 1 : 0.35)
            .accessibilityIdentifier("playlistEdit.moveDown")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.07))
    }

    private func moveFocusedRow(from index: Int, by delta: Int) {
        let target: Int = index + delta
        guard rows.indices.contains(index), rows.indices.contains(target) else { return }
        Haptics.shared.play(.tick)
        withAnimation(.easeInOut(duration: 0.2)) {
            rows.swapAt(index, target)
        }
        focusScrollNonce += 1
    }

    // MARK: - Actions

    private func toggleSelection(_ id: String) {
        Haptics.shared.play(.tick)
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func syncName() {
        guard !nameLoaded else { return }
        let title = item.title.isEmpty ? (page?.title ?? "") : item.title
        if !title.isEmpty {
            name = title
            nameLoaded = true
        }
    }

    private func commitRename() {
        guard let playlist = ownedPlaylist else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != playlist.title else { return }
        Task { await store.renamePlaylist(playlist, to: trimmed) }
    }

    /// The ✓: rename, then the reorder if the rows were dragged, then close. A failed reorder
    /// has already been reported by the store and the page re-read to YouTube's order.
    private func commit() {
        commitRename()
        guard orderChanged else {
            dismiss()
            return
        }
        committing = true
        let final = rows.map(\.song)
        let server = serverRows.map(\.song)
        Task {
            await store.commitPlaylistOrder(item.browseId, final: final, server: server)
            committing = false
            dismiss()
        }
    }

    /// The selected tracks leave in one batch edit. Rows leave the list at once and come back
    /// in place if YouTube refuses.
    private func deleteSelected() {
        let targets = selectedRows.filter { !($0.song.setVideoId ?? "").isEmpty }
        guard !targets.isEmpty, !deleting else { return }
        Haptics.shared.play(.select)
        deleting = true
        let targetIds = Set(targets.map(\.id))
        let before = rows
        rows.removeAll { targetIds.contains($0.id) }
        selected.subtract(targetIds)
        Task {
            let removed = await store.removeSongsFromPlaylist(item.browseId, songs: targets.map(\.song))
            if !removed { rows = before }
            deleting = false
        }
    }

    /// Folds the open page's tracks into the sheet: the page is always in YouTube's order, so it
    /// restates `serverRows`, while a local reorder in progress keeps its order — tracks added
    /// behind the sheet append, tracks removed behind it drop out.
    private func syncFromStore() {
        var counts: [String: Int] = [:]
        let storeTracks = storeSongs.map { song in
            let rowId: String
            if let setVideoId = song.setVideoId, !setVideoId.isEmpty {
                rowId = "set:\(setVideoId)"
            } else {
                let occurrence = counts[song.videoId, default: 0]
                counts[song.videoId] = occurrence + 1
                rowId = "vid:\(song.videoId)#\(occurrence)"
            }
            return ReorderTrack(id: rowId, song: song)
        }
        guard !storeTracks.isEmpty else {
            // A loaded-but-empty page (every track deleted) restates both orders; a page still
            // loading says nothing yet.
            if page?.songs.value != nil {
                serverRows = []
                rows = []
                selected = []
            }
            return
        }
        serverRows = storeTracks
        if rows.isEmpty {
            rows = storeTracks
        } else {
            let storeIds = Set(storeTracks.map(\.id))
            let rowIds = Set(rows.map(\.id))
            rows = rows.filter { storeIds.contains($0.id) } + storeTracks.filter { !rowIds.contains($0.id) }
        }
        selected.formIntersection(Set(rows.map(\.id)))
        applyInitialFocusIfNeeded()
    }

    private func applyInitialFocusIfNeeded() {
        guard !didApplyInitialFocus, let target = focusSong, !rows.isEmpty else { return }
        let matched: ReorderTrack?
        if let setId = target.setVideoId, !setId.isEmpty {
            matched = rows.first(where: { $0.song.setVideoId == setId })
                ?? rows.first(where: { $0.song.videoId == target.videoId })
        } else {
            matched = rows.first(where: { $0.song.videoId == target.videoId })
        }
        guard let matched else { return }
        didApplyInitialFocus = true
        focusedRowId = matched.id
        focusScrollNonce += 1
    }
}

private struct ReorderTrack: Identifiable {
    let id: String
    let song: Song
}

/// One editable track: selection circle, artwork, title/artist. The drag handle on the right is
/// the List edit mode's own.
private struct EditTrackRow: View {
    let song: Song
    let isSelected: Bool
    var isFocused = false
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isSelected ? "Deselect" : "Select")
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 7, preserveAspectRatio: true)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title)
                HStack(spacing: 6) {
                    Text(song.artist)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let duration = song.durationText, !duration.isEmpty {
                        Text("· \(duration)")
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
    }
}

// MARK: - Add songs

/// The + sheet: search YouTube Music, or pick from the playlist's own suggestions when the
/// search box is empty. Tapping a row appends it (duplicates are refused by the add path and
/// reported, not silently added twice).
struct AddSongsSheet: View {
    let item: BrowseItem
    let ownedPlaylist: UserPlaylist?
    let suggested: [Song]
    let existingVideoIds: Set<String>
    var seedSongs: [Song] = []

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Song] = []
    @State private var searching = false
    @State private var addedVideoIds: Set<String> = []
    @State private var addingVideoIds: Set<String> = []
    @State private var terms: [String] = []
    @State private var liveTask: Task<Void, Never>?
    @State private var liveCache: [String: [Song]] = [:]
    @State private var recommendations: [Song] = []
    @State private var loadingRecommendations = false
    @State private var recommendationsLoaded = false
    @State private var previousRecommendationIds: Set<String> = []
    @State private var recommendationTask: Task<Void, Never>?
    @State private var previewPlayer = SongPreviewPlayer()
    @FocusState private var fieldFocused: Bool

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var isTC: Bool { LanguageBundle.isTraditionalChinese }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isShowingRecommendations: Bool { trimmedQuery.isEmpty }

    private var availableSeeds: [Song] {
        let pageSongs: [Song] = store.page(item.browseId)?.songs.value ?? []
        return pageSongs.isEmpty ? seedSongs : pageSongs
    }

    private var fallbackSuggested: [Song] {
        suggested.isEmpty ? (store.page(item.browseId)?.suggestedSongs ?? []) : suggested
    }

    private var knownExisting: Set<String> {
        let pageSongs: [Song] = store.page(item.browseId)?.songs.value ?? []
        var ids: Set<String> = existingVideoIds
        for song in pageSongs { ids.insert(song.videoId) }
        for song in seedSongs { ids.insert(song.videoId) }
        return ids
    }

    private var displayedSongs: [Song] {
        isShowingRecommendations ? recommendations : results
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            searchBar
            sheetContent
        }
        .onChange(of: query) { _, newValue in scheduleLiveSearch(newValue) }
        .task(id: availableSeeds.count) {
            if !recommendationsLoaded && !loadingRecommendations {
                loadRecommendations(forceRefresh: false)
            }
        }
        .onDisappear {
            liveTask?.cancel()
            recommendationTask?.cancel()
            previewPlayer.stop()
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistAddSongs")
        .inAppLayoutDirection()
    }

    private var headerBar: some View {
        HStack {
            Text(isTC ? "新增歌曲" : "Add songs")
                .font(.title3.bold())
            Spacer()
            Button(L10n.done) { dismiss() }
                .font(.body.weight(.semibold))
                .accessibilityIdentifier("playlistEdit.addSongs.done")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(L10n.search, text: $query)
                .focused($fieldFocused)
                .submitLabel(.search)
                .onSubmit {
                    fieldFocused = false
                    Task { await search() }
                }
                .accessibilityIdentifier("playlistEdit.addSongs.search")
            if searching {
                ProgressView().controlSize(.small)
            } else if !query.isEmpty {
                Button {
                    query = ""
                    terms = []
                    results = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.clear)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var sheetContent: some View {
        if isShowingRecommendations {
            recommendationsContent
        } else if results.isEmpty && terms.isEmpty && !searching {
            MessageState(message: L10n.searchEmpty)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { fieldFocused = false }
        } else {
            List {
                ForEach(terms, id: \.self) { term in
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        Text(term).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        query = term
                        fieldFocused = false
                        Task { await search() }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                }
                ForEach(Array(results.enumerated()), id: \.offset) { _, song in
                    addRow(song)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 14))
                        .listRowSeparatorTint(.primary.opacity(0.08))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    @ViewBuilder
    private var recommendationsContent: some View {
        let pageLoading: Bool = (store.page(item.browseId)?.songs.isLoading == true) && availableSeeds.isEmpty
        if (loadingRecommendations || pageLoading) && recommendations.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text(isTC ? "正在依歌單風格尋找推薦…" : "Finding recommendations for this playlist…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = false }
        } else if recommendations.isEmpty {
            VStack(spacing: 0) {
                if !availableSeeds.isEmpty {
                    recommendationsHeader
                }
                MessageState(message: L10n.noTracksHere)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { fieldFocused = false }
            }
        } else {
            List {
                recommendationsHeader
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 4, trailing: 20))
                    .listRowSeparator(.hidden)
                ForEach(recommendations, id: \.videoId) { song in
                    addRow(song)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 14))
                        .listRowSeparatorTint(.primary.opacity(0.08))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private var recommendationsHeader: some View {
        HStack(spacing: 8) {
            Text(isTC ? "為此歌單推薦" : "Recommended for this playlist")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
            Spacer()
            Button {
                Haptics.shared.play(.tap)
                loadRecommendations(forceRefresh: true)
            } label: {
                HStack(spacing: 4) {
                    if loadingRecommendations {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    Text(isTC ? "換一批" : "Refresh")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.accentColor)
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(loadingRecommendations || availableSeeds.isEmpty)
            .accessibilityIdentifier("playlistEdit.addSongs.refresh")
        }
    }

    private func addRow(_ song: Song) -> some View {
        let alreadyIn: Bool = knownExisting.contains(song.videoId) || addedVideoIds.contains(song.videoId)
        let adding: Bool = addingVideoIds.contains(song.videoId)
        let isPreviewPlaying: Bool = previewPlayer.activeVideoId == song.videoId && previewPlayer.isPlaying
        let isPreviewLoading: Bool = previewPlayer.loadingVideoId == song.videoId
        let isPreviewActive: Bool = isPreviewPlaying || isPreviewLoading
        return HStack(spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: 7, preserveAspectRatio: true)
                        .frame(width: 44, height: 44)
                    Circle()
                        .fill(Color.black.opacity(isPreviewActive ? 0.58 : 0.38))
                        .frame(width: 26, height: 26)
                        .overlay {
                            if isPreviewLoading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: isPreviewPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                                    .offset(x: isPreviewPlaying ? 0 : 0.5)
                            }
                        }
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    ExplicitSongTitle(
                        song: song,
                        font: CollectionsType.title,
                        color: isPreviewActive ? Color.accentColor : .primary
                    )
                    HStack(spacing: 5) {
                        Text(song.artist)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let duration = song.durationText, !duration.isEmpty {
                            Text("· \(duration)")
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if fieldFocused { fieldFocused = false }
                Haptics.shared.play(.tap)
                previewPlayer.toggle(song, app: model)
            }
            // Dedicated trailing add button only (never whole-row tap) to prevent accidental adds.
            Button {
                guard !alreadyIn, !adding else { return }
                Haptics.shared.play(.tap)
                Task { await add(song) }
            } label: {
                ZStack {
                    if adding {
                        ProgressView().controlSize(.small)
                    } else if alreadyIn {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(Color.primary.opacity(0.82))
                    }
                }
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(alreadyIn || adding)
            .accessibilityLabel(alreadyIn ? (isTC ? "已加入" : "Added") : (isTC ? "加入歌單" : "Add to playlist"))
        }
        .opacity(alreadyIn ? 0.65 : 1.0)
    }

    private func loadRecommendations(forceRefresh: Bool) {
        recommendationTask?.cancel()
        let seedsPool: [Song] = availableSeeds
        let playlistTitle: String = item.title
        let pageLoaded: Bool = store.page(item.browseId)?.songs.value != nil
        let existingSnapshot: Set<String> = forceRefresh ? knownExisting.union(addedVideoIds) : knownExisting
        let existingSignatures: Set<String> = Set(seedsPool.map(PlaylistSmartRecommender.songSignature))
        let priorIds: Set<String> = forceRefresh ? previousRecommendationIds : []
        let fallbackList: [Song] = fallbackSuggested

        var eligible: [Song] = []
        for song in seedsPool {
            if !song.videoId.isEmpty, song.localUri == nil, SourceRegistry.parseTrackKey(song.videoId) == nil {
                eligible.append(song)
            }
        }
        guard !eligible.isEmpty else {
            let emptyProfile = PlaylistSmartRecommender.analyze(songs: [], playlistTitle: playlistTitle)
            let filtered: [Song] = PlaylistSmartRecommender.rank(
                radioBatches: [],
                artistCatalogue: [],
                styleMatches: [],
                fallback: fallbackList,
                profile: emptyProfile,
                excludingIds: existingSnapshot,
                excludingSignatures: existingSignatures,
                deprioritizing: priorIds,
                limit: 15
            )
            recommendations = filtered
            loadingRecommendations = false
            if pageLoaded || !filtered.isEmpty {
                recommendationsLoaded = true
            }
            return
        }

        let repository = model.repository
        loadingRecommendations = true

        recommendationTask = Task {
            // 1. Analyze playlist language distribution, artist concentration, and genre/style cues off MainActor.
            let profile = await Task.detached(priority: .userInitiated) {
                PlaylistSmartRecommender.analyze(songs: eligible, playlistTitle: playlistTitle)
            }.value
            guard !Task.isCancelled else { return }

            let chosenSeeds = PlaylistSmartRecommender.pickRepresentativeSeeds(from: eligible, profile: profile, count: 5)
            let targetArtists = Array(profile.topArtists.prefix(profile.isArtistConcentrated ? 2 : 1))
                .filter { $0.count >= 2 || profile.isArtistConcentrated }
            let styleQuery = PlaylistSmartRecommender.styleSearchQuery(for: profile)

            enum FetchResult: Sendable {
                case radio([Song])
                case artistCatalogue([Song])
                case styleMatches([Song])
            }

            // 2. Fan out radio seeds, concentrated-artist catalogue lookups, and style query in parallel.
            let fetched = await withTaskGroup(of: FetchResult.self) { group -> (radio: [[Song]], artist: [Song], style: [Song]) in
                for seed in chosenSeeds {
                    let seedVideoId = seed.videoId
                    group.addTask {
                        let list = (try? await repository.radio(videoId: seedVideoId)) ?? []
                        return .radio(list)
                    }
                }
                for topArtist in targetArtists {
                    let artistId = topArtist.artistId
                    let artistName = topArtist.displayName
                    group.addTask {
                        var collected: [Song] = []
                        if let artistId, !artistId.isEmpty,
                           let page = try? await repository.artistPage(browseId: artistId) {
                            collected.append(contentsOf: page.songs)
                        }
                        if collected.count < 8, !artistName.isEmpty,
                           let found = try? await repository.search(query: artistName, filter: .songs) {
                            let byArtist = found.compactMap(\.song).filter {
                                PlaylistSmartRecommender.primaryArtistKey($0.artist) == topArtist.normalized
                                    || $0.artist.localizedCaseInsensitiveContains(artistName)
                            }
                            collected.append(contentsOf: byArtist)
                        }
                        return .artistCatalogue(collected)
                    }
                }
                if let styleQuery {
                    group.addTask {
                        let found = (try? await repository.search(query: styleQuery, filter: .songs)) ?? []
                        return .styleMatches(found.compactMap(\.song))
                    }
                }

                var radioBatches: [[Song]] = []
                var artistTracks: [Song] = []
                var styleTracks: [Song] = []
                for await outcome in group {
                    switch outcome {
                    case .radio(let songs):
                        if !songs.isEmpty { radioBatches.append(songs) }
                    case .artistCatalogue(let songs):
                        artistTracks.append(contentsOf: songs)
                    case .styleMatches(let songs):
                        styleTracks.append(contentsOf: songs)
                    }
                }
                return (radioBatches, artistTracks, styleTracks)
            }
            guard !Task.isCancelled else { return }

            // 3. Deduplicate and rank candidates off MainActor by language fit, artist affinity, and genre match.
            let picked: [Song] = await Task.detached(priority: .userInitiated) {
                PlaylistSmartRecommender.rank(
                    radioBatches: fetched.radio,
                    artistCatalogue: fetched.artist,
                    styleMatches: fetched.style,
                    fallback: fallbackList,
                    profile: profile,
                    excludingIds: existingSnapshot,
                    excludingSignatures: existingSignatures,
                    deprioritizing: priorIds,
                    limit: 15
                )
            }.value
            guard !Task.isCancelled else { return }
            recommendations = picked
            previousRecommendationIds = Set(picked.map(\.videoId))
            recommendationsLoaded = true
            loadingRecommendations = false
        }
    }

    /// Live recommendations as you type: debounced, stale requests cancelled, answers
    /// cached, closest matches ranked first. Suggestions (terms) and songs race in
    /// parallel so neither waits on the other.
    private func scheduleLiveSearch(_ newValue: String) {
        liveTask?.cancel()
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            terms = []
            results = []
            searching = false
            return
        }
        if let cached = liveCache[trimmed.lowercased()] { results = cached }
        liveTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            searching = true
            async let fetchedTerms = try? model.repository.searchSuggestions(input: trimmed)
            async let fetchedSongs = try? model.repository.searchTypeahead(input: trimmed)
            let (termList, page) = await (fetchedTerms, fetchedSongs)
            guard !Task.isCancelled,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            searching = false
            if let termList {
                terms = Array(LiveSearchRanking.rankTerms(termList, query: trimmed)
                    .filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }.prefix(3))
            }
            if let page {
                let songs = LiveSearchRanking.rankSongs(page.rows.compactMap(\.song), query: trimmed)
                if liveCache.count > 60 { liveCache.removeAll() }
                liveCache[trimmed.lowercased()] = songs
                results = songs
            }
        }
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            return
        }
        searching = true
        let found = (try? await model.repository.search(query: trimmed, filter: .songs)) ?? []
        results = LiveSearchRanking.rankSongs(found.compactMap(\.song), query: trimmed)
        searching = false
    }

    private func add(_ song: Song) async {
        guard let ownedPlaylist else { return }
        addingVideoIds.insert(song.videoId)
        let outcome = await store.addToPlaylist(ownedPlaylist, songs: [song])
        addingVideoIds.remove(song.videoId)
        switch outcome {
        case true?:
            addedVideoIds.insert(song.videoId)
            store.notify(L10n.songAlreadyInPlaylist, AppSymbol.check)
        case false?:
            addedVideoIds.insert(song.videoId)
            Haptics.shared.play(.select)
            store.notify(L10n.songAddedToPlaylist, AppSymbol.playlistAdd)
        case nil:
            store.notify(L10n.failed, AppSymbol.error)
        }
    }
}

// MARK: - Isolated 30-second Lossy Preview Player

/// Lightweight standalone `AVPlayer` for 30-second song previews inside ``AddSongsSheet``.
///
/// Strictly resolves YouTube's standard lossy AAC stream via `AppModel.youTubeStreams` (completely
/// bypassing `SourceResolver`, lossless plugins such as Muzo Data, and lossless caches) and never
/// modifies the main `PlayerController` queue or playhead.
@MainActor
@Observable
final class SongPreviewPlayer {
    private(set) var activeVideoId: String?
    private(set) var loadingVideoId: String?
    private(set) var isPlaying = false

    @ObservationIgnored nonisolated(unsafe) private var avPlayer: AVPlayer?
    @ObservationIgnored nonisolated(unsafe) private var resolveTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var stopTimerTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var generation: Int = 0

    private static let maxPreviewSeconds: Int = 30

    func toggle(_ song: Song, app: AppModel) {
        guard !song.videoId.isEmpty else { return }
        if activeVideoId == song.videoId || loadingVideoId == song.videoId {
            stop()
            return
        }
        stop()

        // Pause the main player without touching its queue or position.
        if app.player.playWhenReady {
            app.player.pause()
        }

        generation += 1
        let mine = generation
        loadingVideoId = song.videoId
        let resolver = app.youTubeStreams

        resolveTask = Task { @MainActor [weak self] in
            // Force standard lossy YouTube stream only — zero external lossless plugin calls.
            let lossyRequest = StreamRequest(
                tier: .capped(kbps: 128),
                purpose: .playback,
                permittedSources: [.youtube],
                waitsForSources: false,
                readsAheadFromSources: false
            )
            let stream = try? await resolver.resolveStream(for: song, request: lossyRequest)
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            guard let stream else {
                self.loadingVideoId = nil
                return
            }

            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)

            let options: [String: Any]? = stream.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]
            let asset = AVURLAsset(url: stream.url, options: options)
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            player.automaticallyWaitsToMinimizeStalling = true

            self.endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == mine else { return }
                    self.stop()
                }
            }

            self.avPlayer = player
            self.loadingVideoId = nil
            self.activeVideoId = song.videoId
            self.isPlaying = true
            player.play()

            self.stopTimerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.maxPreviewSeconds))
                guard !Task.isCancelled, let self, self.generation == mine else { return }
                self.stop()
            }
        }
    }

    func stop() {
        generation += 1
        resolveTask?.cancel()
        resolveTask = nil
        stopTimerTask?.cancel()
        stopTimerTask = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        avPlayer?.pause()
        avPlayer?.replaceCurrentItem(with: nil)
        avPlayer = nil
        activeVideoId = nil
        loadingVideoId = nil
        isPlaying = false
    }

    deinit {
        resolveTask?.cancel()
        stopTimerTask?.cancel()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        avPlayer?.pause()
    }
}

// MARK: - Smart Playlist Recommendation Engine

/// Local composition analyzer and weighted ranker for playlist "Add songs" recommendations.
///
/// Analyzes the playlist's existing tracks for:
/// 1. Language distribution (Japanese / Korean / Chinese / English / Other) via Unicode scalars.
/// 2. High-frequency artist concentration (single-artist or narrow-artist playlists).
/// 3. Genre / style cues (R&B, Hip-Hop/Rap, Classical, Ballad, Rock, Electronic, Jazz, Anime, etc.).
enum PlaylistSmartRecommender {
    enum LanguageBucket: Hashable, Sendable {
        case japanese, korean, chinese, english, other

        var queryPrefix: String? {
            switch self {
            case .japanese: return "Japanese"
            case .korean: return "Korean"
            case .chinese: return "華語"
            case .english: return "English"
            case .other: return nil
            }
        }
    }

    enum StyleTag: Hashable, Sendable, CaseIterable {
        case rnb, hiphop, classical, ballad, rock, electronic, jazz, anime, lofi, acoustic

        var keywords: [String] {
            switch self {
            case .rnb: return ["r&b", "rnb", "soul", "neo-soul", "節奏藍調"]
            case .hiphop: return ["rap", "hip-hop", "hip hop", "hiphop", "trap", "drill", "cypher", "freestyle", "饒舌", "嘻哈", "說唱"]
            case .classical: return ["classical", "sonata", "concerto", "symphony", "nocturne", "prelude", "etude", "chopin", "bach", "mozart", "beethoven", "debussy", "rachmaninoff", "vivaldi", "tchaikovsky", "古典", "交響", "協奏曲", "奏鳴曲", "鋼琴曲"]
            case .ballad: return ["ballad", "抒情", "情歌", "慢歌", "治癒", "失戀"]
            case .rock: return ["rock", "metal", "punk", "grunge", "alt-rock", "搖滾", "樂團"]
            case .electronic: return ["edm", "house", "techno", "trance", "dubstep", "synthwave", "electronic", "電音", "舞曲"]
            case .jazz: return ["jazz", "bossa", "swing", "blues", "爵士", "藍調"]
            case .anime: return ["anime", "ost", "opening", "ending", "動畫", "動漫", "日劇", "主題曲"]
            case .lofi: return ["lo-fi", "lofi", "chill", "ambient", "放鬆", "讀書"]
            case .acoustic: return ["acoustic", "unplugged", "folk", "民謠", "木吉他"]
            }
        }

        var searchTerm: String {
            switch self {
            case .rnb: return "R&B Soul"
            case .hiphop: return "Hip-Hop Rap"
            case .classical: return "Classical Piano"
            case .ballad: return "抒情"
            case .rock: return "Rock"
            case .electronic: return "Electronic"
            case .jazz: return "Jazz"
            case .anime: return "Anime OST"
            case .lofi: return "Lo-Fi Chill"
            case .acoustic: return "Acoustic"
            }
        }
    }

    struct ArtistStat: Sendable {
        let normalized: String
        let displayName: String
        let artistId: String?
        let count: Int
        let share: Double
    }

    struct PlaylistProfile: Sendable {
        let languageShares: [LanguageBucket: Double]
        let dominantLanguage: LanguageBucket?
        let dominantLanguageShare: Double
        let topArtists: [ArtistStat]
        let artistShares: [String: Double]
        let isArtistConcentrated: Bool
        let styleTags: [StyleTag]
    }

    static func songSignature(_ song: Song) -> String {
        let title = song.title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = primaryArtistKey(song.artist)
        return "\(title)|\(artist)"
    }

    static func primaryArtistKey(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folded.isEmpty else { return "" }
        let separators = [",", "&", " feat. ", " ft. ", " featuring ", " x ", "、", "/", " • ", " · "]
        var primary = folded
        for sep in separators {
            if let range = primary.range(of: sep) {
                let candidate = String(primary[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { primary = candidate }
            }
        }
        return primary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func detectLanguage(title: String, artist: String) -> LanguageBucket {
        let combined = "\(title) \(artist)"
        var kana = 0
        var hangul = 0
        var cjk = 0
        var latin = 0
        for scalar in combined.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) || (0xFF66...0xFF9F).contains(v) {
                kana += 1
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) {
                hangul += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            } else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                latin += 1
            }
        }
        if kana > 0 { return .japanese }
        if hangul > 0 { return .korean }
        if cjk > 0 { return .chinese }
        if latin > 0 { return .english }
        return .other
    }

    static func analyze(songs: [Song], playlistTitle: String) -> PlaylistProfile {
        let total = max(songs.count, 1)
        var langCounts: [LanguageBucket: Int] = [:]
        var artistCounts: [String: Int] = [:]
        var artistDisplay: [String: String] = [:]
        var artistIds: [String: String] = [:]
        var styleScores: [StyleTag: Int] = [:]

        // Playlist title carries a strong style cue (e.g. "深夜 R&B", "古典鋼琴", "J-Pop 動畫").
        let titleLower = playlistTitle.lowercased()
        for tag in StyleTag.allCases {
            if tag.keywords.contains(where: { titleLower.contains($0) }) {
                styleScores[tag, default: 0] += 6
            }
        }

        for song in songs {
            let lang = detectLanguage(title: song.title, artist: song.artist)
            langCounts[lang, default: 0] += 1

            let artistKey = primaryArtistKey(song.artist)
            if !artistKey.isEmpty {
                artistCounts[artistKey, default: 0] += 1
                if artistDisplay[artistKey] == nil {
                    artistDisplay[artistKey] = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if artistIds[artistKey] == nil, let aid = song.artistId, !aid.isEmpty {
                    artistIds[artistKey] = aid
                }
            }

            let haystack = "\(song.title) \(song.artist) \(song.albumName ?? "")".lowercased()
            for tag in StyleTag.allCases {
                if tag.keywords.contains(where: { haystack.contains($0) }) {
                    styleScores[tag, default: 0] += 1
                }
            }
        }

        var langShares: [LanguageBucket: Double] = [:]
        for (lang, count) in langCounts {
            langShares[lang] = Double(count) / Double(total)
        }
        let dominant = langShares.max(by: { $0.value < $1.value })

        let sortedArtists: [ArtistStat] = artistCounts
            .map { key, count in
                ArtistStat(
                    normalized: key,
                    displayName: artistDisplay[key] ?? key,
                    artistId: artistIds[key],
                    count: count,
                    share: Double(count) / Double(total)
                )
            }
            .sorted { $0.count > $1.count }

        let artistShares = Dictionary(uniqueKeysWithValues: sortedArtists.map { ($0.normalized, $0.share) })
        let top1Share = sortedArtists.first?.share ?? 0
        let top2Share = sortedArtists.prefix(2).reduce(0.0) { $0 + $1.share }
        let concentrated = top1Share >= 0.35
            || ((sortedArtists.first?.count ?? 0) >= 3 && top1Share >= 0.25)
            || (sortedArtists.count >= 2 && top2Share >= 0.60)

        let detectedStyles = styleScores
            .filter { $0.value >= 2 }
            .sorted { $0.value > $1.value }
            .prefix(2)
            .map(\.key)

        return PlaylistProfile(
            languageShares: langShares,
            dominantLanguage: dominant?.key,
            dominantLanguageShare: dominant?.value ?? 0,
            topArtists: Array(sortedArtists.prefix(5)),
            artistShares: artistShares,
            isArtistConcentrated: concentrated,
            styleTags: Array(detectedStyles)
        )
    }

    /// Selects representative seed tracks biased toward the playlist's dominant language and
    /// highest-frequency artists (while still randomizing within strata so "Refresh" varies).
    static func pickRepresentativeSeeds(from eligible: [Song], profile: PlaylistProfile, count: Int) -> [Song] {
        guard eligible.count > count else { return eligible.shuffled() }
        let topArtistKeys = Set(profile.topArtists.prefix(3).map(\.normalized))
        var prioritized: [Song] = []
        var secondary: [Song] = []
        for song in eligible.shuffled() {
            let lang = detectLanguage(title: song.title, artist: song.artist)
            let artistKey = primaryArtistKey(song.artist)
            let matchesLang = profile.dominantLanguage == nil || lang == profile.dominantLanguage
            let matchesArtist = topArtistKeys.contains(artistKey)
            if matchesLang && (matchesArtist || !profile.isArtistConcentrated) {
                prioritized.append(song)
            } else {
                secondary.append(song)
            }
        }
        var picked: [Song] = []
        var usedArtists: Set<String> = []
        for song in prioritized {
            let key = primaryArtistKey(song.artist)
            if profile.isArtistConcentrated || usedArtists.insert(key).inserted {
                picked.append(song)
                if picked.count >= count { return picked }
            }
        }
        for song in prioritized + secondary where !picked.contains(where: { $0.videoId == song.videoId }) {
            picked.append(song)
            if picked.count >= count { break }
        }
        return picked
    }

    static func styleSearchQuery(for profile: PlaylistProfile) -> String? {
        guard let topStyle = profile.styleTags.first else { return nil }
        if let prefix = profile.dominantLanguage?.queryPrefix, profile.dominantLanguageShare >= 0.45 {
            return "\(prefix) \(topStyle.searchTerm)"
        }
        return topStyle.searchTerm
    }

    static func rank(
        radioBatches: [[Song]],
        artistCatalogue: [Song],
        styleMatches: [Song],
        fallback: [Song],
        profile: PlaylistProfile,
        excludingIds: Set<String>,
        excludingSignatures: Set<String>,
        deprioritizing: Set<String>,
        limit: Int
    ) -> [Song] {
        struct Candidate {
            var song: Song
            var radioHits: Int = 0
            var fromArtistCatalogue: Bool = false
            var fromStyleQuery: Bool = false
        }

        var byId: [String: Candidate] = [:]
        var seenSignatures = excludingSignatures

        func ingest(_ song: Song, isRadio: Bool = false, isArtistCatalogue: Bool = false, isStyle: Bool = false) {
            let vid = song.videoId
            guard !vid.isEmpty, !excludingIds.contains(vid) else { return }
            if var existing = byId[vid] {
                if isRadio { existing.radioHits += 1 }
                if isArtistCatalogue { existing.fromArtistCatalogue = true }
                if isStyle { existing.fromStyleQuery = true }
                byId[vid] = existing
                return
            }
            let sig = songSignature(song)
            guard seenSignatures.insert(sig).inserted else { return }
            byId[vid] = Candidate(
                song: song,
                radioHits: isRadio ? 1 : 0,
                fromArtistCatalogue: isArtistCatalogue,
                fromStyleQuery: isStyle
            )
        }

        for batch in radioBatches {
            for song in batch { ingest(song, isRadio: true) }
        }
        for song in artistCatalogue { ingest(song, isArtistCatalogue: true) }
        for song in styleMatches { ingest(song, isStyle: true) }
        for song in fallback { ingest(song) }

        let topArtistShare = profile.topArtists.first?.share ?? 0
        let stronglyMonoLanguage = profile.dominantLanguageShare >= 0.65

        let scored: [(song: Song, score: Double, lang: LanguageBucket, artistKey: String)] = byId.values.map { candidate in
            let song = candidate.song
            let lang = detectLanguage(title: song.title, artist: song.artist)
            let artistKey = primaryArtistKey(song.artist)
            var score = Double.random(in: 0...4.0)

            // 1. Language distribution fit (highest priority for matching playlist language ratio).
            let langShare = profile.languageShares[lang] ?? 0
            if stronglyMonoLanguage && langShare < 0.05 {
                score -= 28
            } else {
                score += langShare * 45
            }

            // 2. High-frequency artist concentration & multi-seed collaborative signal.
            let artistShare = profile.artistShares[artistKey] ?? 0
            if artistShare > 0 {
                let concentrationBonus = profile.isArtistConcentrated ? (20 + artistShare * 28) : (10 + artistShare * 18)
                score += min(42, concentrationBonus)
            }
            if candidate.fromArtistCatalogue {
                score += profile.isArtistConcentrated ? 14 : 6
            }
            if candidate.radioHits > 1 {
                score += min(20, Double(candidate.radioHits - 1) * 9)
            }

            // 3. Genre / style alignment.
            if candidate.fromStyleQuery {
                score += 16
            }
            if !profile.styleTags.isEmpty {
                let text = "\(song.title) \(song.artist) \(song.albumName ?? "")".lowercased()
                if profile.styleTags.contains(where: { tag in tag.keywords.contains(where: { text.contains($0) }) }) {
                    score += 18
                }
            }

            // 4. Refresh freshness.
            if deprioritizing.contains(song.videoId) {
                score -= 40
            }
            return (song, score, lang, artistKey)
        }
        .sorted { $0.score > $1.score }

        // Per-artist cap adapts to artist concentration: single-artist playlists get generous
        // missing-catalogue tracks plus closely related peers; diverse playlists stay varied.
        let maxPerArtist: Int
        if topArtistShare >= 0.70 {
            maxPerArtist = 8
        } else if profile.isArtistConcentrated {
            maxPerArtist = 5
        } else {
            maxPerArtist = 2
        }

        // Soft language quota aligned with the playlist's actual language proportions.
        var langCaps: [LanguageBucket: Int] = [:]
        if !profile.languageShares.isEmpty {
            for (lang, share) in profile.languageShares {
                let quota = max(1, Int((share * Double(limit)).rounded(.up)) + 1)
                langCaps[lang] = quota
            }
        }

        var selected: [Song] = []
        var overflow: [Song] = []
        var usedPerArtist: [String: Int] = [:]
        var usedPerLang: [LanguageBucket: Int] = [:]

        for item in scored {
            let artistCount = usedPerArtist[item.artistKey, default: 0]
            let langCount = usedPerLang[item.lang, default: 0]
            let langCap = langCaps[item.lang] ?? (stronglyMonoLanguage ? 1 : limit)
            if artistCount < maxPerArtist && langCount < langCap {
                selected.append(item.song)
                usedPerArtist[item.artistKey] = artistCount + 1
                usedPerLang[item.lang] = langCount + 1
                if selected.count >= limit { return selected }
            } else {
                overflow.append(item.song)
            }
        }

        if selected.count < limit {
            for song in overflow {
                selected.append(song)
                if selected.count >= limit { break }
            }
        }
        return selected
    }
}
