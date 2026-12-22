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
            SongRowArtwork(song: song, side: 48, cornerRadius: AppTheme.artCorner)
                .overlay {
                    if isCurrent {
                        Circle()
                            .fill(.black.opacity(0.52))
                            .frame(width: 28, height: 28)
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .semibold))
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

/// Spotify-style two-stage elastic spring-back horizontal swipe for song rows in BitChord's theme,
/// powered by a lightweight UIKit `UIPanGestureRecognizer` + `UIGestureRecognizerDelegate`:
/// - **Zero vertical scroll interference**: `gestureRecognizerShouldBegin(_:)` checks pan velocity
///   (`abs(velocity.x) > abs(velocity.y) * 1.25`) and immediately returns `false` for vertical scrolls
///   so `UIScrollView` owns vertical scrolling with zero hijacking or delay.
/// - **Zero tap / `•••` / long-press blocking**: each row mounts only a non-interactive anchor view
///   (`isUserInteractionEnabled = false`, `hitTest` returns `nil`), while a single shared pan
///   recognizer per `UIScrollView` routes horizontal swipes to the touched row.
/// - **Right pull (left → right, exposing leading side)**: Play Next (`AppSymbol.playNext` /
///   `text.insert`), transitioning from dark frosted glass to BitChord's crimson `AppTheme.accentRed`.
/// - **Left pull (right → left, exposing trailing side)**: Add to Queue (`AppSymbol.addToQueue` /
///   `text.append`), transitioning from dark frosted glass to deep indigo-violet (`#4F46E5`).
/// - **Edge guards**: yields the rightmost 28 pt to the playlist fast scrubber and the leftmost 24 pt
///   to iOS navigation back-swipe.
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
    fileprivate static let maxTravel: CGFloat = 112
    fileprivate static let rightEdgeGuard: CGFloat = 28
    fileprivate static let leftBackSwipeGuard: CGFloat = 24
    fileprivate static let horizontalDominanceRatio: CGFloat = 1.25

    /// Deep indigo-violet for Add to Queue (harmonious with BitChord dark mode, distinct from accentRed).
    private static let addToQueueAccent = Color(red: 0x4F / 255, green: 0x46 / 255, blue: 0xE5 / 255)
    private static let restGlassFill = Color(white: 0.16, opacity: 0.92)
    private static let restGlassSheen = Color.white.opacity(0.06)

    fileprivate enum SwipeDirection: Equatable {
        case playNext   // Right pull (dx > 0, exposes leading)
        case addToQueue // Left pull (dx < 0, exposes trailing)
    }

    @State private var offset: CGFloat = 0
    @State private var armed = false
    @State private var direction: SwipeDirection?

    func body(content: Content) -> some View {
        if enabled {
            ZStack {
                revealBackground
                content
                    .offset(x: offset)
            }
            .clipped()
            .background(
                RowSwipeAnchorRepresentable(
                    canPlayNext: onPlayNext != nil,
                    canAddToQueue: onAddToQueue != nil,
                    onChanged: handlePanChanged,
                    onEnded: handlePanEnded
                )
                .allowsHitTesting(false)
            )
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
            let iconName: String = isRightPull ? AppSymbol.playNext : AppSymbol.addToQueue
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
                        .scaleEffect(armed ? 1.22 : 0.96)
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

    private func handlePanChanged(_ translationX: CGFloat) {
        let candidateDirection: SwipeDirection?
        if translationX > 0 && onPlayNext != nil {
            candidateDirection = .playNext
        } else if translationX < 0 && onAddToQueue != nil {
            candidateDirection = .addToQueue
        } else {
            candidateDirection = nil
        }

        guard let activeDirection = candidateDirection else {
            if offset != 0 { offset = 0 }
            if armed { armed = false }
            return
        }

        direction = activeDirection
        let rawMagnitude = abs(translationX)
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

    private func handlePanEnded(cancelled: Bool) {
        let triggeredDirection = (!cancelled && armed) ? direction : nil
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

// MARK: - UIKit Horizontal Row Swipe Coordinator (Zero Vertical Scroll Conflict)

/// Passive non-interactive anchor placed in a row's `.background` so the owning `UIScrollView`'s
/// shared ``RowSwipeCoordinator`` can hit-test horizontal swipes without adding any view that
/// could swallow taps, `•••` button presses, long presses, or vertical scrolling.
private struct RowSwipeAnchorRepresentable: UIViewRepresentable {
    let canPlayNext: Bool
    let canAddToQueue: Bool
    let onChanged: (CGFloat) -> Void
    let onEnded: (Bool) -> Void

    func makeUIView(context: Context) -> RowSwipeAnchorUIView {
        let view = RowSwipeAnchorUIView()
        view.update(canPlayNext: canPlayNext, canAddToQueue: canAddToQueue, onChanged: onChanged, onEnded: onEnded)
        return view
    }

    func updateUIView(_ uiView: RowSwipeAnchorUIView, context: Context) {
        uiView.update(canPlayNext: canPlayNext, canAddToQueue: canAddToQueue, onChanged: onChanged, onEnded: onEnded)
        uiView.attachIfNeeded()
    }

    static func dismantleUIView(_ uiView: RowSwipeAnchorUIView, coordinator: ()) {
        uiView.detach()
    }
}

@MainActor
private final class RowSwipeAnchorUIView: UIView {
    var canPlayNext = false
    var canAddToQueue = false
    var onChanged: ((CGFloat) -> Void)?
    var onEnded: ((Bool) -> Void)?

    private weak var coordinator: RowSwipeCoordinator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Never participate in touch hit-testing so SwiftUI tap, `•••` button, and long-press
    /// recognizers always receive touches directly.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    func update(
        canPlayNext: Bool,
        canAddToQueue: Bool,
        onChanged: @escaping (CGFloat) -> Void,
        onEnded: @escaping (Bool) -> Void
    ) {
        self.canPlayNext = canPlayNext
        self.canAddToQueue = canAddToQueue
        self.onChanged = onChanged
        self.onEnded = onEnded
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachIfNeeded()
        } else {
            detach()
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if window != nil {
            attachIfNeeded()
        }
    }

    func attachIfNeeded() {
        guard window != nil else { return }
        guard let host = resolveHostView() else { return }
        let target = RowSwipeCoordinator.shared(for: host)
        if coordinator !== target {
            coordinator?.unregister(self)
            coordinator = target
            target.register(self)
        }
    }

    func detach() {
        coordinator?.unregister(self)
        coordinator = nil
    }

    private func resolveHostView() -> UIView? {
        var current = superview
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView {
                return scrollView
            }
            current = candidate.superview
        }
        return superview
    }
}

/// Manages a single `UIPanGestureRecognizer` per `UIScrollView` (or fallback container) so 500+
/// song playlists incur zero gesture overhead and native vertical scrolling is never intercepted.
@MainActor
private final class RowSwipeCoordinator: NSObject, UIGestureRecognizerDelegate {
    private static let registry = NSMapTable<UIView, RowSwipeCoordinator>.weakToStrongObjects()

    private weak var hostView: UIView?
    private var panGesture: UIPanGestureRecognizer?
    private let anchors = NSHashTable<RowSwipeAnchorUIView>.weakObjects()
    private weak var activeAnchor: RowSwipeAnchorUIView?

    static func shared(for hostView: UIView) -> RowSwipeCoordinator {
        if let existing = registry.object(forKey: hostView) {
            return existing
        }
        let created = RowSwipeCoordinator(hostView: hostView)
        registry.setObject(created, forKey: hostView)
        return created
    }

    private init(hostView: UIView) {
        self.hostView = hostView
        super.init()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.delaysTouchesBegan = false
        pan.cancelsTouchesInView = true
        hostView.addGestureRecognizer(pan)
        self.panGesture = pan
    }

    func register(_ anchor: RowSwipeAnchorUIView) {
        anchors.add(anchor)
    }

    func unregister(_ anchor: RowSwipeAnchorUIView) {
        if activeAnchor === anchor {
            activeAnchor = nil
        }
        anchors.remove(anchor)
        if anchors.allObjects.isEmpty, let panGesture, let hostView {
            hostView.removeGestureRecognizer(panGesture)
            self.panGesture = nil
            Self.registry.removeObject(forKey: hostView)
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === panGesture,
              let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let hostView else {
            return false
        }

        // If the scroll view is already actively scrolling or decelerating vertically, never hijack.
        if let scrollView = hostView as? UIScrollView, scrollView.isDragging || scrollView.isDecelerating {
            return false
        }

        // Strict velocity & translation dominance check: ANY vertical scroll immediately returns
        // false so `UIScrollView.panGestureRecognizer` receives 100% unobstructed vertical scrolling.
        let velocity = pan.velocity(in: hostView)
        let translation = pan.translation(in: hostView)
        let horizontalVelocity = abs(velocity.x) > abs(velocity.y) * SwipeToQueue.horizontalDominanceRatio && abs(velocity.x) > 1
        let horizontalTranslation = abs(translation.x) > abs(translation.y) * SwipeToQueue.horizontalDominanceRatio && abs(translation.x) >= 6
        guard horizontalVelocity || horizontalTranslation else {
            return false
        }
        let dirX: CGFloat = abs(velocity.x) > 1 ? velocity.x : translation.x

        // Preserve iOS left-edge interactive pop swipe in NavigationStack.
        if dirX > 0, let window = hostView.window {
            let pointInWindow = pan.location(in: window)
            if pointInWindow.x < SwipeToQueue.leftBackSwipeGuard {
                return false
            }
        }

        let locationInHost = pan.location(in: hostView)
        guard let matched = hitRowAnchor(at: locationInHost, in: hostView) else {
            return false
        }

        // Yield the rightmost ~28 pt edge to the playlist fast scrubber hot zone.
        let localPoint = hostView.convert(locationInHost, to: matched)
        guard matched.bounds.width > SwipeToQueue.rightEdgeGuard,
              localPoint.x < matched.bounds.width - SwipeToQueue.rightEdgeGuard else {
            return false
        }

        // Only claim the drag if this row supports the swiped direction.
        if dirX > 0 && !matched.canPlayNext { return false }
        if dirX < 0 && !matched.canAddToQueue { return false }

        activeAnchor = matched
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === panGesture,
              let scrollView = hostView as? UIScrollView else {
            return false
        }
        // Only the owning scroll view's vertical pan waits a single frame for our velocity check:
        // vertical scrolls fail `gestureRecognizerShouldBegin` immediately with zero lag, while
        // horizontal row swipes cleanly prevent accidental vertical jitter.
        return otherGestureRecognizer === scrollView.panGestureRecognizer
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    // MARK: - Pan Handling

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let hostView, let anchor = activeAnchor else {
            if pan.state == .ended || pan.state == .cancelled || pan.state == .failed {
                activeAnchor = nil
            }
            return
        }

        switch pan.state {
        case .began, .changed:
            let translationX = pan.translation(in: hostView).x
            anchor.onChanged?(translationX)
        case .ended:
            activeAnchor = nil
            anchor.onEnded?(false)
        case .cancelled, .failed:
            activeAnchor = nil
            anchor.onEnded?(true)
        default:
            break
        }
    }

    private func hitRowAnchor(at pointInHost: CGPoint, in hostView: UIView) -> RowSwipeAnchorUIView? {
        for anchor in anchors.allObjects {
            guard anchor.window === hostView.window, !anchor.isHidden, anchor.bounds.height > 1 else { continue }
            let rectInHost = anchor.convert(anchor.bounds, to: hostView)
            if rectInHost.contains(pointInHost) {
                return anchor
            }
        }
        return nil
    }
}
