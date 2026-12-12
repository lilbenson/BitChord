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
import SwiftUI

struct PlaylistReorderSheet: View {
    let item: BrowseItem

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ReorderTrack] = []
    /// The rows in the order YouTube holds them, for the reorder commit's diff.
    @State private var serverRows: [ReorderTrack] = []
    @State private var selected: Set<String> = []
    @State private var name = ""
    @State private var nameLoaded = false
    @State private var showingAddSongs = false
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
                          existingVideoIds: Set(rows.map(\.song.videoId)))
        }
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
        VStack(spacing: 8) {
            ArtworkImage(page?.thumbnailUrl ?? item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: AppTheme.artCorner)
                .artworkFrame(72, cornerRadius: AppTheme.artCorner)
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
            List {
                ForEach(rows) { row in
                    EditTrackRow(song: row.song, isSelected: selected.contains(row.id)) {
                        toggleSelection(row.id)
                    }
                    .listRowBackground(Color.clear)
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
        }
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
    @FocusState private var fieldFocused: Bool

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var shown: [Song] {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return suggested.isEmpty ? (store.page(item.browseId)?.suggestedSongs ?? []) : suggested
        }
        return results
    }
    private var knownExisting: Set<String> {
        existingVideoIds.union((store.page(item.browseId)?.songs.value ?? []).map(\.videoId))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(LanguageBundle.isTraditionalChinese ? "新增歌曲" : "Add songs")
                    .font(.title3.bold())
                Spacer()
                Button(L10n.done) { dismiss() }
                    .font(.body.weight(.semibold))
                    .accessibilityIdentifier("playlistEdit.addSongs.done")
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(L10n.search, text: $query)
                    .focused($fieldFocused)
                    .submitLabel(.search)
                    .onSubmit { fieldFocused = false; Task { await search() } }
                    .accessibilityIdentifier("playlistEdit.addSongs.search")
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            if shown.isEmpty && terms.isEmpty {
                MessageState(message: query.isEmpty ? L10n.noTracksHere : L10n.searchEmpty)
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
                        .onTapGesture { query = term }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    }
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, song in
                        addRow(song)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                            .listRowSeparatorTint(.primary.opacity(0.08))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .simultaneousGesture(
            SpatialTapGesture()
                .onEnded { value in
                    if value.location.y > 130 { fieldFocused = false }
                }
        )
        .onChange(of: query) { _, newValue in scheduleLiveSearch(newValue) }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistAddSongs")
        .inAppLayoutDirection()
    }

    private func addRow(_ song: Song) -> some View {
        let alreadyIn = knownExisting.contains(song.videoId) || addedVideoIds.contains(song.videoId)
        let adding = addingVideoIds.contains(song.videoId)
        return HStack(spacing: 12) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(44, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if adding {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: alreadyIn ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3)
                    .foregroundStyle(alreadyIn ? Color.accentColor : Color.secondary)
            }
        }
        .contentShape(Rectangle())
        .opacity(alreadyIn ? 0.55 : 1)
        .onTapGesture {
            guard !alreadyIn, !adding else { return }
            Task { await add(song) }
        }
        .accessibilityAddTraits(.isButton)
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
