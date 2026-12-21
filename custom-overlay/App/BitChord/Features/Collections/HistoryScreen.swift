import BitChordCore
import PlaybackQueue
import SwiftUI

/// What the account has been listening to, most recent first (ports ui/screens/HistoryScreen.kt).
///
/// Renders progressively inside a `LazyVStack` (initial viewport window expanding on scroll) and
/// defers background history refresh + cover prefetching off the push transition so tapping
/// "Show all" from Recently Played responds to vertical scrolling immediately with zero stall.
struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player

    @State private var visibleCount = 30
    @State private var scrubberBridge = PlaylistScrubberBridge()

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    var body: some View {
        let store = store
        ScrollViewReader { _ in
            ScrollView {
                LazyVStack(spacing: 0) {
                    switch store.history {
                    case .loading:
                        ForEach(0..<10, id: \.self) { _ in SongRowSkeleton() }
                    case .error(let message):
                        MessageState(message: message, actionLabel: L10n.tryAgain) {
                            Task { await store.loadHistory(force: true) }
                        }
                    case .success(let songs):
                        let count = min(songs.count, visibleCount)
                        ForEach(0..<count, id: \.self) { index in
                            let song = songs[index]
                            CollectionsSongRow(
                                song: song,
                                trailingPadding: PlaylistTrackScrubberMetrics.rowTrailingClearance
                            ) {
                                player.play(songs, startAt: index, source: QueueSource(title: L10n.history, type: .history))
                            } onMore: {
                                model.router.present(.songActions(song))
                            }
                            .id("history:\(index)")
                            .onAppear {
                                if index + 10 >= count, count < songs.count {
                                    visibleCount = min(songs.count, count + 40)
                                }
                                if index % 4 == 0 {
                                    prefetchCoversAsync(after: index, in: songs)
                                }
                            }
                            if index < count - 1 { RowDivider(color: Color(.separator).opacity(0.5)) }
                        }
                    }
                }
                .background(PlaylistScrollViewAnchor(bridge: scrubberBridge))
            }
            .playlistFastScrubber(scrubberBridge, topInset: 8, bottomInset: 0, trackStartOffset: 0)
            .softTopScrollEdge()
            .collectionsListBottomInset()
        }
        .navigationTitle(L10n.history)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await store.loadHistory(force: true)
        }
        .task(id: store.service.listenerKey) {
            // Let the NavigationStack push transition finish smoothly before checking for updates.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await store.loadHistory()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.history")
    }

    private func prefetchCoversAsync(after index: Int, in songs: [Song]) {
        let slice = Array(songs.dropFirst(index + 1).prefix(8).compactMap(\.thumbnailUrl))
        guard !slice.isEmpty else { return }
        let pixels = ArtworkSize.row
        Task.detached(priority: .utility) {
            let urls = slice.compactMap { Artwork.resized($0, to: pixels).flatMap(URL.init(string:)) }
            guard !urls.isEmpty else { return }
            await MainActor.run {
                ArtworkImageCache.shared.prefetch(urls, pixels: pixels)
            }
        }
    }
}
