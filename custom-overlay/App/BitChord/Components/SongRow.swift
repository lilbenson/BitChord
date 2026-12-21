import BitChordCore
import SwiftUI
import UIKit

// Ports the song row of ui/components/Common.kt (SongRow, ExplicitSongTitle) and the swipe-to-
// queue plumbing MainActivity.kt gave every list.

/// One track in a list: artwork (or a track number), title with the explicit badge, artist, and a
/// More button. Long-press opens the song actions sheet; a horizontal swipe queues the track (play
/// next or add to queue, per the setting); the playing track is highlighted.
struct SongRow: View {
    let song: Song
    /// Shown instead of the artwork on album pages (the track number).
    var number: Int?
    /// Replaces the artist line (e.g. "Song • Artist • 3:20" on search results).
    var subtitle: String?
    /// Whether the swipe queues the row. Off on the queue panel itself.
    var swipeToQueue = true
    let onTap: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        let rowState = player.rowPlaybackState(for: song)
        SongRowBody(
            song: song,
            number: number,
            subtitle: subtitle,
            swipeToQueue: swipeToQueue,
            isCurrent: rowState.isCurrent,
            isPlaying: rowState.isPlaying,
            onTap: onTap,
            onMore: { router.present(.songActions(song)) },
            onPlayNext: { player.playNext([song]) },
            onAddToQueue: { player.addToQueue([song]) }
        )
        .equatable()
    }
}

private struct SongRowBody: View, Equatable {
    let song: Song
    let number: Int?
    let subtitle: String?
    let swipeToQueue: Bool
    let isCurrent: Bool
    let isPlaying: Bool
    let onTap: () -> Void
    let onMore: () -> Void
    let onPlayNext: () -> Void
    let onAddToQueue: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.song == rhs.song
            && lhs.number == rhs.number
            && lhs.subtitle == rhs.subtitle
            && lhs.swipeToQueue == rhs.swipeToQueue
            && lhs.isCurrent == rhs.isCurrent
            && lhs.isPlaying == rhs.isPlaying
    }

    var body: some View {
        HStack(spacing: 12) {
            leading(isCurrent: isCurrent, isPlaying: isPlaying)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: AppTheme.Typeface.title, color: isCurrent ? .accentColor : .primary)
                Text(subtitle ?? song.artist)
                    .font(AppTheme.Typeface.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let duration = song.durationText, !duration.isEmpty, subtitle == nil {
                Text(duration)
                    .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button {
                Haptics.shared.play(.tap)
                onMore()
            } label: {
                Image(systemName: AppSymbol.more)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.more)
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMore()
        }
        .modifier(SwipeToQueue(enabled: swipeToQueue, onPlayNext: onPlayNext, onAddToQueue: onAddToQueue))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("songRow")
        .accessibilityAction(named: Text(L10n.playNext), onPlayNext)
        .accessibilityAction(named: Text(L10n.addToQueue), onAddToQueue)
    }

    @ViewBuilder
    private func leading(isCurrent: Bool, isPlaying: Bool) -> some View {
        if let number {
            ZStack {
                if isCurrent {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("\(number)")
                        .font(AppTheme.Typeface.bodySmall.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 28)
        } else {
            ArtworkImage(song: song, pixels: ArtworkSize.row, preserveAspectRatio: true)
                .frame(width: 48, height: 48)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: AppTheme.artCorner, style: .continuous).fill(.black.opacity(0.35))
                        Image(systemName: "waveform")
                            .foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    }
                }
        }
    }
}

/// A title with YouTube Music's "E" badge when the track is explicit (Common.kt's
/// ExplicitSongTitle).
struct ExplicitSongTitle: View {
    let song: Song
    var font: Font = AppTheme.Typeface.title
    var color: Color = .primary

    var body: some View {
        HStack(spacing: 4) {
            Text(song.title)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
            if song.isExplicit == true {
                Image(systemName: AppSymbol.explicit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Explicit")
            }
        }
    }
}

/// Spotify-style two-stage elastic spring-back horizontal swipe for song rows in BitChord's theme:
/// - **Right pull (left → right, exposing leading side)**: Play Next (`text.line.first.and.arrowtriangle.forward`),
///   shifting from dark frosted gray to BitChord's primary crimson accent (`AppTheme.accentRed`) once past threshold.
/// - **Left pull (right → left, exposing trailing side)**: Add to Queue (`text.badge.plus`),
///   shifting from dark frosted gray to a deep indigo-violet accent once past threshold.
/// - **Direction lock & edge guard**: locks horizontally only when `abs(dx) > abs(dy) * 1.3 && abs(dx) >= 12`
///   and yields the trailing 28 pt edge to the right-edge playlist fast scrubber.
/// - **State isolation**: all drag state stays local to the dragged row so vertical scrolling and sibling
///   rows in 500+ track playlists never re-render.
struct SwipeToQueue: ViewModifier {
    let enabled: Bool
    let onPlayNext: (() -> Void)?
    let onAddToQueue: (() -> Void)?

    /// Two-way Spotify-style initializer: right pull = Play Next, left pull = Add to Queue.
    init(
        enabled: Bool,
        onPlayNext: @escaping () -> Void,
        onAddToQueue: @escaping () -> Void
    ) {
        self.enabled = enabled
        self.onPlayNext = onPlayNext
        self.onAddToQueue = onAddToQueue
    }

    /// Backwards-compatible initializer for callers passing a single swipe action (e.g. local rows).
    init(enabled: Bool, playNext: Bool, action: @escaping () -> Void) {
        self.enabled = enabled
        if playNext {
            self.onPlayNext = action
            self.onAddToQueue = nil
        } else {
            self.onPlayNext = nil
            self.onAddToQueue = action
        }
    }

    static let threshold: CGFloat = 68
    private static let maxTravel: CGFloat = 112
    private static let rightEdgeGuard: CGFloat = 28
    private static let horizontalStartSlop: CGFloat = 12
    private static let horizontalDominanceRatio: CGFloat = 1.3

    /// Deep indigo-violet for Add to Queue (harmonious with BitChord dark mode, distinct from accentRed).
    private static let addToQueueAccent = Color(red: 0x4F / 255, green: 0x46 / 255, blue: 0xE5 / 255)
    private static let restGlassFill = Color(white: 0.16, opacity: 0.92)
    private static let restGlassSheen = Color.white.opacity(0.06)

    private enum SwipeDirection: Equatable {
        case playNext   // Right pull (dx > 0, exposes leading)
        case addToQueue // Left pull (dx < 0, exposes trailing)
    }

    /// Plain (non-observed) storage for the row width so layout measurements never trigger redraws.
    private final class WidthBox {
        var width: CGFloat = 0
    }

    @State private var offset: CGFloat = 0
    @State private var armed = false
    @State private var direction: SwipeDirection?
    @State private var lockedAxis: Axis?
    @State private var rejectedRightEdge = false
    @State private var widthBox = WidthBox()
    @GestureState private var gestureActive = false

    func body(content: Content) -> some View {
        if enabled {
            ZStack {
                revealBackground
                content
                    .offset(x: offset)
            }
            .clipped()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                widthBox.width = width
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .updating($gestureActive) { _, state, _ in state = true }
                    .onChanged { value in
                        handleChanged(value)
                    }
                    .onEnded { _ in
                        handleEnded()
                    }
            )
            .onChange(of: gestureActive) { _, active in
                if !active && (offset != 0 || armed || lockedAxis != nil || rejectedRightEdge) {
                    resetRow(triggerAction: false)
                }
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private var revealBackground: some View {
        if abs(offset) > 1, let direction {
            let isRightPull = direction == .playNext
            let activeColor: Color = isRightPull ? AppTheme.accentRed : Self.addToQueueAccent
            let fillColor: Color = armed ? activeColor : Self.restGlassFill
            let iconName: String = isRightPull
                ? "text.line.first.and.arrowtriangle.forward"
                : "text.badge.plus"
            let revealWidth = min(max(abs(offset) + 12, 0), Self.maxTravel + 16)

            HStack(spacing: 0) {
                if !isRightPull { Spacer(minLength: 0) }
                ZStack {
                    fillColor
                    if !armed {
                        Self.restGlassSheen
                    }
                    Image(systemName: iconName)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .scaleEffect(armed ? 1.24 : 0.96)
                        .animation(.spring(response: 0.24, dampingFraction: 0.55), value: armed)
                }
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity)
                .animation(.easeOut(duration: 0.18), value: armed)
                if isRightPull { Spacer(minLength: 0) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func handleChanged(_ value: DragGesture.Value) {
        if lockedAxis == nil && !rejectedRightEdge {
            // Yield the rightmost ~28 pt edge to the playlist fast scrubber hot zone.
            if widthBox.width > 0 && value.startLocation.x >= widthBox.width - Self.rightEdgeGuard {
                rejectedRightEdge = true
                return
            }
            let absX = abs(value.translation.width)
            let absY = abs(value.translation.height)
            if absX >= Self.horizontalStartSlop && absX > absY * Self.horizontalDominanceRatio {
                lockedAxis = .horizontal
            } else if absY >= 10 && absX <= absY * Self.horizontalDominanceRatio {
                lockedAxis = .vertical
                return
            } else {
                return
            }
        }

        guard lockedAxis == .horizontal, !rejectedRightEdge else { return }

        let dx = value.translation.width
        let candidateDirection: SwipeDirection?
        if dx > 0 && onPlayNext != nil {
            candidateDirection = .playNext
        } else if dx < 0 && onAddToQueue != nil {
            candidateDirection = .addToQueue
        } else {
            candidateDirection = nil
        }

        guard let activeDirection = candidateDirection else {
            if offset != 0 { offset = 0 }
            if armed { armed = false }
            direction = nil
            return
        }

        direction = activeDirection
        let rawMagnitude = abs(dx)
        let dampedMagnitude: CGFloat
        if rawMagnitude <= Self.threshold {
            dampedMagnitude = rawMagnitude
        } else {
            let excess = rawMagnitude - Self.threshold
            dampedMagnitude = min(Self.threshold + excess * 0.28, Self.maxTravel)
        }
        offset = activeDirection == .playNext ? dampedMagnitude : -dampedMagnitude

        let nowArmed = rawMagnitude >= Self.threshold
        if nowArmed != armed {
            armed = nowArmed
            if nowArmed {
                let impact = UIImpactFeedbackGenerator(style: .medium)
                impact.impactOccurred()
            }
        }
    }

    private func handleEnded() {
        let shouldTrigger = lockedAxis == .horizontal && !rejectedRightEdge && armed
        resetRow(triggerAction: shouldTrigger)
    }

    private func resetRow(triggerAction: Bool) {
        let triggeredDirection = triggerAction ? direction : nil
        lockedAxis = nil
        rejectedRightEdge = false
        armed = false
        withAnimation(.spring(response: 0.36, dampingFraction: 0.82)) {
            offset = 0
        }
        if let triggeredDirection {
            switch triggeredDirection {
            case .playNext:
                onPlayNext?()
            case .addToQueue:
                onAddToQueue?()
            }
        }
    }
}
