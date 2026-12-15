import Foundation
import BitChordCore

// Ports the pure half of playback/QueueShuffle.kt and `queueStartIndex` from
// playback/PlayerConnection.kt. The stateful toggle lives on PlaybackQueueController.

/// Shuffle as an edit to the queue, not a playback mode.
///
/// A player-level shuffle leaves the queue exactly as it is and draws the next track from a hidden
/// random order, so the queue panel shows one running order while the player follows another — the
/// user sees the album listed in order and hears it jumping about. Toggling shuffle here rearranges
/// the queue itself and leaves playback strictly sequential: what the queue shows is what plays, in
/// that order. The order the queue was in beforehand is kept so the toggle can be undone.
///
/// User-queued tracks (USER_QUEUE) are never shuffled: they reflect deliberate intent and stay
/// pinned at the front. CONTEXT and AUTOPLAY tracks are shuffled among themselves.
///
/// Rearranging is worked out as a permutation of the upcoming stretch and applied to the queue in
/// one edit, which is where the size of the queue stops mattering.
public enum QueueShuffle {

    /// Shuffles `indices`, the positions of one queue section.
    public typealias Shuffler = @Sendable ([Int]) -> [Int]

    /// The system random shuffle.
    public static let randomShuffler: Shuffler = { $0.shuffled() }

    /// The order a queue should go in when it is started while shuffle is on: the track the user
    /// picked leads, the user queue follows untouched, then the context and AutoPlay sections each
    /// at random. Returns the ordered queue and the pre-shuffle order (entry ids) that turning
    /// shuffle off restores.
    public static func startingOrder(
        _ songs: [Song],
        startIndex: Int,
        shuffler: Shuffler = randomShuffler
    ) -> (queue: [Song], original: [String]) {
        guard !songs.isEmpty else { return ([], []) }
        let start = min(max(startIndex, 0), songs.count - 1)
        let original = songs.map(\.shuffleIdentity)
        let rest = songs.enumerated().filter { $0.offset != start }.map(\.element)
        let userQueue = rest.filter { $0.queueTier == .userQueue }
        let context = rest.filter { $0.queueTier == .context }
        let autoplay = rest.filter { $0.queueTier == .autoplay }
        let queue = [songs[start]]
            + userQueue
            + shuffler(Array(context.indices)).map { context[$0] }
            + shuffler(Array(autoplay.indices)).map { autoplay[$0] }
        return (queue, original)
    }

    /// Where each upcoming slot's new occupant stands now, as indices into `upcoming`, for turning
    /// shuffle on: USER_QUEUE in place at the front, then CONTEXT shuffled, then AUTOPLAY shuffled.
    public static func shuffledOrder(upcoming: [Song], shuffler: Shuffler = randomShuffler) -> [Int] {
        let user = upcoming.indices.filter { upcoming[$0].queueTier == .userQueue }
        let context = upcoming.indices.filter { upcoming[$0].queueTier == .context }
        let autoplay = upcoming.indices.filter { upcoming[$0].queueTier == .autoplay }
        return user
            + avoidIdentityShuffle(original: context, shuffled: shuffledSection(context, shuffler))
            + avoidIdentityShuffle(original: autoplay, shuffled: shuffledSection(autoplay, shuffler))
    }

    /// Randomises one section: `shuffler` permutes the section's own positions, which map back onto
    /// its queue indices.
    private static func shuffledSection(_ indices: [Int], _ shuffler: Shuffler) -> [Int] {
        shuffler(Array(indices.indices)).map { indices[$0] }
    }

    /// Never returns a section's unchanged order when at least two tracks can move. A mathematically
    /// valid identity shuffle is surprisingly common in short queues (one chance in two for two
    /// tracks), and reads exactly like the first tap was ignored.
    public static func avoidIdentityShuffle(original: [Int], shuffled: [Int]) -> [Int] {
        guard original.count > 1, shuffled == original else { return shuffled }
        return Array(shuffled.dropFirst()) + [shuffled[0]]
    }

    /// Where each of `upcoming` belongs once `original` is put back, as indices into `upcoming`.
    ///
    /// Each track still queued goes back to where it stood in the old order. Whatever is left over
    /// was queued after the shuffle and was never part of that order, so it keeps its place at the
    /// end. A track named by `original` that has since been removed is simply skipped.
    ///
    /// Written against a map of the positions each id holds rather than by searching `upcoming`
    /// once per entry, because the queues this runs on are playlists: a linear search per track is
    /// a million comparisons over a thousand-track queue, on the frame that handles the tap. A queue
    /// holding the same track twice hands its copies out in the order they stand in, which is what
    /// keeps both of them.
    public static func restoreOrder(upcoming: [String], original: [String]) -> [Int] {
        var positions: [String: [Int]] = [:]
        positions.reserveCapacity(upcoming.count)
        for (index, id) in upcoming.enumerated() {
            positions[id, default: []].append(index)
        }
        // A read cursor per id rather than removeFirst, which is linear on an Array.
        var cursors: [String: Int] = [:]
        var placed = [Bool](repeating: false, count: upcoming.count)
        var out: [Int] = []
        out.reserveCapacity(upcoming.count)
        for id in original {
            guard let slots = positions[id] else { continue }
            let cursor = cursors[id, default: 0]
            guard cursor < slots.count else { continue }
            cursors[id] = cursor + 1
            placed[slots[cursor]] = true
            out.append(slots[cursor])
        }
        for index in upcoming.indices where !placed[index] { out.append(index) }
        return out
    }

    /// `order` with the sections strictly maintained: USER_QUEUE, then CONTEXT, then AUTOPLAY.
    public static func sectioned(_ order: [Int], upcoming: [Song]) -> [Int] {
        order.filter { upcoming[$0].queueTier == .userQueue }
            + order.filter { upcoming[$0].queueTier == .context }
            + order.filter { upcoming[$0].queueTier == .autoplay }
    }

    /// Restores the upcoming queue when shuffle is turned off, resuming from the track immediately
    /// after `currentIdentity` in `original` rather than restarting from index 0.
    ///
    /// - `USER_QUEUE` tracks stay pinned at the front in their existing order.
    /// - `CONTEXT` tracks that stood *after* `currentIdentity` in `original` follow in their
    ///   original order, trailed by any context tracks added after shuffle began. Context tracks
    ///   that stood at or before `currentIdentity` in `original` are omitted from `Up Next`.
    /// - `AUTOPLAY` tracks follow at the end in their restored order.
    ///
    /// If `currentIdentity` is absent from `original` (for instance after relaunching from a
    /// persisted queue snapshot whose pre-shuffle order was not stored), falls back to
    /// ``restoreOrder(upcoming:original:)`` so no upcoming tracks are unexpectedly dropped.
    public static func restoreUpcomingAfterCurrent(
        upcoming: [Song],
        currentIdentity: String?,
        original: [String]
    ) -> [Song] {
        guard !upcoming.isEmpty else { return [] }

        guard let currentIdentity,
              let currentOrigIndex = original.firstIndex(of: currentIdentity)
        else {
            let order: [Int] = restoreOrder(upcoming: upcoming.map(\.shuffleIdentity), original: original)
            let sectionedOrder: [Int] = sectioned(order, upcoming: upcoming)
            return sectionedOrder.map { upcoming[$0] }
        }

        let userQueue: [Song] = upcoming.filter { $0.queueTier == .userQueue }
        let context: [Song] = upcoming.filter { $0.queueTier == .context }
        let autoplay: [Song] = upcoming.filter { $0.queueTier == .autoplay }

        let beforeOrAtIds: Set<String> = Set(original.prefix(currentOrigIndex + 1))
        let afterIds: [String] = Array(original.dropFirst(currentOrigIndex + 1))

        var contextPositions: [String: [Int]] = [:]
        contextPositions.reserveCapacity(context.count)
        for (index, song) in context.enumerated() {
            contextPositions[song.shuffleIdentity, default: []].append(index)
        }

        var cursors: [String: Int] = [:]
        var placed: [Bool] = Array(repeating: false, count: context.count)
        var restoredContext: [Song] = []
        restoredContext.reserveCapacity(context.count)

        for id in afterIds {
            guard let slots = contextPositions[id] else { continue }
            let cursor = cursors[id, default: 0]
            guard cursor < slots.count else { continue }
            cursors[id] = cursor + 1
            let slot = slots[cursor]
            placed[slot] = true
            restoredContext.append(context[slot])
        }

        // Preserve context tracks added after shuffle (not present in `original`),
        // while omitting tracks that belong at or before `currentOrigIndex`.
        for index in context.indices where !placed[index] {
            let song = context[index]
            if !beforeOrAtIds.contains(song.shuffleIdentity) {
                restoredContext.append(song)
            }
        }

        let restoredAutoplay: [Song]
        if autoplay.isEmpty {
            restoredAutoplay = []
        } else {
            let autoplayOrder: [Int] = restoreOrder(upcoming: autoplay.map(\.shuffleIdentity), original: original)
            restoredAutoplay = autoplayOrder.map { autoplay[$0] }
        }

        return userQueue + restoredContext + restoredAutoplay
    }

    /// Where playback starts in a newly started queue: the selected track is moved to the head
    /// when the queue is shuffled, so it starts there rather than at its unshuffled index.
    public static func queueStartIndex(requestedIndex: Int, itemCount: Int, shuffled: Bool) -> Int {
        shuffled ? 0 : min(max(requestedIndex, 0), max(itemCount - 1, 0))
    }
}
