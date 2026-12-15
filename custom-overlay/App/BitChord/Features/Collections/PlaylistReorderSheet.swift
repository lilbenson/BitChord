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

import BitChordCore
import InnerTube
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
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(44, cornerRadius: 7)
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
        return HStack(spacing: 12) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(44, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title)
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
            .contentShape(Rectangle())
            .onTapGesture {
                if fieldFocused { fieldFocused = false }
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
        let pageLoaded: Bool = store.page(item.browseId)?.songs.value != nil
        let existingSnapshot: Set<String> = forceRefresh ? knownExisting.union(addedVideoIds) : knownExisting
        let priorIds: Set<String> = forceRefresh ? previousRecommendationIds : []
        let fallbackList: [Song] = fallbackSuggested

        var eligible: [Song] = []
        for song in seedsPool {
            if !song.videoId.isEmpty, song.localUri == nil, SourceRegistry.parseTrackKey(song.videoId) == nil {
                eligible.append(song)
            }
        }
        guard !eligible.isEmpty else {
            let filtered: [Song] = Self.selectRecommendations(
                batches: [],
                fallback: fallbackList,
                excluding: existingSnapshot,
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

        let seedCount: Int = min(eligible.count, 5)
        let chosenSeeds: [Song] = Array(eligible.shuffled().prefix(seedCount))
        let repository = model.repository
        loadingRecommendations = true

        recommendationTask = Task {
            let batches: [[Song]] = await withTaskGroup(of: [Song].self) { group in
                for seed in chosenSeeds {
                    let seedVideoId: String = seed.videoId
                    group.addTask {
                        let fetched: [Song]? = try? await repository.radio(videoId: seedVideoId)
                        return fetched ?? []
                    }
                }
                var collected: [[Song]] = []
                for await list in group {
                    if !list.isEmpty { collected.append(list) }
                }
                return collected
            }
            guard !Task.isCancelled else { return }
            let picked: [Song] = Self.selectRecommendations(
                batches: batches,
                fallback: fallbackList,
                excluding: existingSnapshot,
                deprioritizing: priorIds,
                limit: 15
            )
            recommendations = picked
            previousRecommendationIds = Set(picked.map(\.videoId))
            recommendationsLoaded = true
            loadingRecommendations = false
        }
    }

    private static func selectRecommendations(
        batches: [[Song]],
        fallback: [Song],
        excluding: Set<String>,
        deprioritizing: Set<String>,
        limit: Int
    ) -> [Song] {
        var interleaved: [Song] = []
        let shuffledBatches: [[Song]] = batches.map { $0.shuffled() }
        var maxLen = 0
        for batch in shuffledBatches {
            if batch.count > maxLen { maxLen = batch.count }
        }
        if maxLen > 0 {
            for idx in 0..<maxLen {
                for batch in shuffledBatches {
                    if idx < batch.count { interleaved.append(batch[idx]) }
                }
            }
        }
        interleaved.append(contentsOf: fallback)

        var seenIds: Set<String> = excluding
        var seenSignatures: Set<String> = []
        var fresh: [Song] = []
        var recycled: [Song] = []

        for song in interleaved {
            let vid: String = song.videoId
            guard !vid.isEmpty, !seenIds.contains(vid) else { continue }
            let sig: String = "\(song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            guard !seenSignatures.contains(sig) else { continue }
            seenIds.insert(vid)
            seenSignatures.insert(sig)
            if deprioritizing.contains(vid) {
                recycled.append(song)
            } else {
                fresh.append(song)
            }
        }

        if fresh.count >= limit {
            return Array(fresh.prefix(limit))
        }
        let needed: Int = limit - fresh.count
        return fresh + Array(recycled.prefix(needed))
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
