// Playlist Edit sheet, modelled on Apple Music's playlist editor: the name at the top, one row
// per track with a selection circle on the left and the drag handle on the right, a trash button
// bottom-left for the selected tracks and a + bottom-right to add songs. Description and
// visibility are deliberately not edited here (no store API for them yet).
//
// The reorder itself is the existing one: List + onMove, persisted by
// CollectionsStore.reorderPlaylist. Adding goes through addToPlaylist (duplicate-checked) or, for
// YouTube's own suggestions, addSuggestedSong.

import BitChordCore
import SwiftUI

struct PlaylistReorderSheet: View {
    let item: BrowseItem

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ReorderTrack] = []
    @State private var selected: Set<String> = []
    @State private var name = ""
    @State private var nameLoaded = false
    @State private var showingAddSongs = false
    @State private var deleting = false

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var page: DetailPage? { store.page(item.browseId) }
    private var storeSongs: [Song] { page?.songs.value ?? [] }
    private var canMove: Bool { store.isPlaylistReorderable(item.browseId) && rows.count >= 2 }
    /// The account's own playlist, when it is one: rename, delete and add all need it.
    private var ownedPlaylist: UserPlaylist? {
        store.service.isSignedIn ? store.editablePlaylist(item.browseId) : nil
    }
    private var selectedRows: [ReorderTrack] { rows.filter { selected.contains($0.id) } }
    private var canDeleteSelected: Bool {
        ownedPlaylist != nil && !deleting
            && selectedRows.contains { !($0.song.setVideoId ?? "").isEmpty }
    }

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
            syncRows()
            syncName()
            if store.page(item.browseId)?.songs.value == nil {
                await store.openPage(item.browseId, seed: item, type: .playlist)
            }
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(item.browseId)
            syncRows()
            syncName()
        }
        .onChange(of: storeSongs.map(\.id)) { _, newIds in
            if newIds != rows.map(\.song.id) {
                syncRows()
            }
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

    /// ✕ on the left, the red ✓ on the right, as in Apple Music. The ✓ also commits a rename.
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
            .accessibilityLabel(L10n.cancel)
            .accessibilityIdentifier("playlistEdit.close")
            Spacer()
            Button {
                Haptics.shared.play(.tap)
                commitRename()
                dismiss()
            } label: {
                Image(systemName: "checkmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.red))
            }
            .buttonStyle(.plain)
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
                if store.isPageLoading(item.browseId) {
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
            .disabled(ownedPlaylist == nil)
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
        if store.isPageLoading(item.browseId) && rows.isEmpty {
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
                    store.reorderPlaylist(item.browseId, fromOffsets: offsets, toOffset: destination)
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

    /// One API call per track, in list order — a burst of parallel edits is what YouTube
    /// rate-limits. Rows leave the list at once; the page behind the sheet follows each removal.
    private func deleteSelected() {
        let targets = selectedRows.filter { !($0.song.setVideoId ?? "").isEmpty }
        guard !targets.isEmpty, !deleting else { return }
        Haptics.shared.play(.select)
        deleting = true
        let targetIds = Set(targets.map(\.id))
        rows.removeAll { targetIds.contains($0.id) }
        selected.subtract(targetIds)
        Task {
            for row in targets {
                await store.removeFromPlaylist(item.browseId, song: row.song)
            }
            deleting = false
        }
    }

    private func syncRows() {
        var counts: [String: Int] = [:]
        rows = storeSongs.map { song in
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
private struct AddSongsSheet: View {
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

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var shown: [Song] {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suggested : results
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Add songs")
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
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                    .accessibilityIdentifier("playlistEdit.addSongs.search")
                if searching { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            if shown.isEmpty {
                MessageState(message: query.isEmpty ? L10n.noTracksHere : L10n.searchEmpty)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, song in
                        addRow(song)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                            .listRowSeparatorTint(.primary.opacity(0.08))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistAddSongs")
        .inAppLayoutDirection()
    }

    private func addRow(_ song: Song) -> some View {
        let alreadyIn = existingVideoIds.contains(song.videoId) || addedVideoIds.contains(song.videoId)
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

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            return
        }
        searching = true
        let rows = (try? await model.repository.search(query: trimmed, filter: .songs)) ?? []
        results = rows.compactMap(\.song)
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
