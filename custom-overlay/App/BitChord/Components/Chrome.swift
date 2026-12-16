import BitChordCore
import Observation
import SwiftUI

// Ports the app's chrome: ui/components/{FrostedTopBar, TopFadeBlur, BottomFadeScrim,
// SearchField, QueueActionNotice, ArtworkBackdrop}.kt. Android faked Apple's materials with a
// haze library; SwiftUI's materials are the real thing.

/// A frosted bar background (FrostedTopBar.kt), or a solid one with "Reduce dynamic blur" on.
struct FrostedBackground: View {
    var reduceBlur = false

    var body: some View {
        if reduceBlur {
            Rectangle().fill(Color(.systemBackground))
        } else {
            Rectangle().fill(.bar)
        }
    }
}

/// Fades the page out under the floating bars at the foot of the screen (BottomFadeScrim.kt).
struct BottomFadeScrim: View {
    var height: CGFloat = 120

    var body: some View {
        LinearGradient(
            colors: [Color(.systemBackground).opacity(0), Color(.systemBackground).opacity(0.85)],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Fades content out under the status bar (TopFadeBlur.kt).
struct TopFadeScrim: View {
    var height: CGFloat = 60

    var body: some View {
        LinearGradient(
            colors: [Color(.systemBackground).opacity(0.9), Color(.systemBackground).opacity(0)],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The search field (SearchField.kt): magnifier, text, clear button; submit runs the search.
struct SearchField: View {
    @Binding var text: String
    var prompt: String = L10n.searchHint
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search).foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .focused(focus)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(onSubmit)
                .accessibilityIdentifier("search.field")
            if !text.isEmpty {
                Button {
                    text = ""
                    // Clearing is to type something else: focus and the keyboard stay (Android's
                    // focusRequester.requestFocus() + keyboardController.show()).
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.clearSearch)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The toast a queue action leaves above the mini player (QueueActionNotice.kt): "Song added to
/// queue", "Only the host can do that". It clears itself after a moment.
struct QueueNoticeView: View {
    let notice: QueueNotice

    var body: some View {
        HStack(spacing: 8) {
            if let symbol = notice.symbol {
                Image(systemName: symbol)
            }
            Text(notice.message)
                .lineLimit(2)
        }
        .font(AppTheme.Typeface.bodySmall.weight(.semibold))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityIdentifier("queueNotice")
    }
}

/// Blurred, dimmed artwork filling a page's background (ArtworkBackdrop.kt), for Now Playing and
/// page headers.
struct ArtworkBackdrop: View {
    let artwork: String?
    var blurRadius: CGFloat = 60
    var dim: Double = 0.35

    var body: some View {
        GeometryReader { proxy in
            ArtworkImage(artwork, pixels: ArtworkSize.header, cornerRadius: 0)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .blur(radius: blurRadius, opaque: true)
                .overlay(Color.black.opacity(dim))
                .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// Apple Music's top edge: content scrolling under the status bar and floating chrome
    /// dissolves in a soft blur instead of hitting the hard dark shadow iOS 26 draws by
    /// default under a transparent navigation bar. No-op before iOS 26, whose bar already
    /// carries its own material.
    @ViewBuilder
    func softTopScrollEdge() -> some View {
        // compiler(>=6.2) is Xcode 26+, whose SDK knows the iOS 26 scroll-edge API;
        // older toolchains (e.g. a macos-15 runner) compile this as a no-op.
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// No top edge effect at all, for detail pages whose artwork header runs under a
    /// transparent bar: the default hard shadow would darken the artwork, and a soft blur
    /// would smear it. The bar gains its material once the header scrolls under it
    /// (`toolbarBackground`), so the title never sits on bare content.
    @ViewBuilder
    func hiddenTopScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// ``hiddenTopScrollEdge()`` while the header artwork owns the top of the page, the soft blur
    /// edge once the page is in a filtering state (list search) or landscape split-pane so rows
    /// scrolling under the bar dissolve instead of showing through behind navigation controls.
    /// Uses a single non-branching modifier chain so toggling `hidden` never rebuilds `ScrollView`.
    @ViewBuilder
    func topScrollEdge(hidden: Bool) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectHidden(hidden, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Apple Music's bottom edge: content scrolling underneath the floating Liquid Glass tab bar,
    /// detached search button, and mini player dissolves in a soft blur pocket instead of sharp
    /// text or bright white album art bleeding through the glass.
    @ViewBuilder
    func softBottomScrollEdge() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Adds comfortable bottom scroll clearance so the final card, row, or button (e.g. Discord
    /// preview's "Listen on YouTube Music", Settings footer, Home shelves, Explore cards) always
    /// scrolls fully clear above the floating TabBar + MiniPlayer in portrait, while staying tidy
    /// in landscape where navigation lives in the leading sidebar rail.
    func tabScrollBottomClearance(minimumClearance: CGFloat = 28) -> some View {
        modifier(TabScrollBottomClearance(minimumClearance: minimumClearance))
    }

    /// Reports vertical scroll direction to ``BottomChromeState`` so scrolling down smoothly
    /// collapses the portrait floating TabBar + MiniPlayer into the compact 3-segment row and
    /// scrolling back up expands it again.
    @ViewBuilder
    func trackBottomChromeScroll() -> some View {
        if #available(iOS 18.0, *) {
            modifier(BottomChromeScrollTracker())
        } else {
            self
        }
    }
}

/// Shared scroll-collapse controller for the portrait floating bottom chrome.
/// Observed ONLY by ``FloatingPortraitBottomChrome`` so state flips never invalidate or re-layout
/// underlying ``ScrollView`` / ``List`` trees.
@MainActor
@Observable
final class BottomChromeState {
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.86)

    var isCollapsed: Bool = false

    func setCollapsed(_ collapsed: Bool) {
        guard collapsed != isCollapsed else { return }
        withAnimation(Self.spring) {
            isCollapsed = collapsed
        }
    }

    func collapse() {
        setCollapsed(true)
    }

    func expand() {
        setCollapsed(false)
    }
}

private struct ActiveBottomChromeTabKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// True only for the currently visible portrait tab so hidden tabs in the ZStack never
    /// drive the shared ``BottomChromeState``.
    var isActiveBottomChromeTab: Bool {
        get { self[ActiveBottomChromeTabKey.self] }
        set { self[ActiveBottomChromeTabKey.self] = newValue }
    }
}

/// Shared dark frosted-glass surface for the portrait floating TabBar, collapsed circular
/// buttons, and MiniPlayer capsule so every bottom chrome element matches in contrast, specular
/// hairline border, and drop shadow without letting bright artwork or dense text bleed through.
struct FloatingChromeSurface<S: InsettableShape>: View {
    let shape: S
    var reduceBlur: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let rimColor = colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.08)
        Group {
            if reduceBlur {
                shape.fill(Color(.secondarySystemBackground))
            } else {
                ZStack {
                    if colorScheme == .dark {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color.black.opacity(0.38))
                    } else {
                        shape.fill(.regularMaterial)
                        shape.fill(Color(.systemBackground).opacity(0.32))
                    }
                }
            }
        }
        .overlay(shape.strokeBorder(rimColor, lineWidth: 0.75))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 12, y: 4)
    }
}

/// Non-observable mutable reference box for ``BottomChromeScrollTracker``. Storing per-tick scroll
/// math outside `@State` guarantees ZERO SwiftUI body invalidations while scrolling at 120 Hz.
@available(iOS 18.0, *)
@MainActor
private final class ScrollTrackerBox {
    var phase: ScrollPhase = .idle
    var lastOffset: CGFloat?
    var accumulator: CGFloat = 0
    var lastToggle: ContinuousClock.Instant?

    static let collapseThreshold: CGFloat = 28
    static let expandThreshold: CGFloat = 20
    static let cooldown: Duration = .milliseconds(180)

    func reset() {
        accumulator = 0
        lastOffset = nil
    }

    func updatePhase(_ newPhase: ScrollPhase) {
        phase = newPhase
        if newPhase == .idle || newPhase == .tracking {
            accumulator = 0
        }
    }

    /// Evaluates scroll geometry and returns a new target collapse boolean ONLY when the target
    /// genuinely needs to flip from `currentlyCollapsed`; returns `nil` on every no-op tick.
    func nextCollapseState(offset: CGFloat, maxOffset: CGFloat, currentlyCollapsed: Bool) -> Bool? {
        // Short pages that barely scroll never collapse.
        guard maxOffset > 96 else {
            lastOffset = offset
            accumulator = 0
            return currentlyCollapsed ? false : nil
        }

        // Reaching or animating back to the top always expands the bar immediately.
        if offset <= 8 {
            lastOffset = offset
            accumulator = 0
            if currentlyCollapsed {
                lastToggle = .now
                return false
            }
            return nil
        }

        // Only actual user dragging or momentum deceleration flips collapse state; programmatic
        // layout updates or async loads simply resync the baseline offset without triggering UI.
        guard phase == .interacting || phase == .decelerating else {
            lastOffset = offset
            return nil
        }

        // Ignore bottom rubber-band overscroll so bouncing never inverts state.
        if offset > maxOffset + 4 {
            lastOffset = offset
            return nil
        }

        guard let prev = lastOffset else {
            lastOffset = offset
            return nil
        }
        let delta = offset - prev
        lastOffset = offset

        // Filter sub-pixel jitter and abrupt layout jumps.
        guard abs(delta) >= 0.5, abs(delta) < 140 else { return nil }

        // Reset accumulated travel whenever vertical scroll direction reverses.
        if (delta > 0 && accumulator < 0) || (delta < 0 && accumulator > 0) {
            accumulator = 0
        }
        accumulator += delta

        let now = ContinuousClock.now
        if let lastToggle, now - lastToggle < Self.cooldown {
            return nil
        }

        if !currentlyCollapsed && accumulator >= Self.collapseThreshold {
            accumulator = 0
            lastToggle = now
            return true
        }
        if currentlyCollapsed && accumulator <= -Self.expandThreshold {
            accumulator = 0
            lastToggle = now
            return false
        }
        return nil
    }
}

@available(iOS 18.0, *)
private struct BottomChromeScrollTracker: ViewModifier {
    private struct Metrics: Equatable {
        let offset: CGFloat
        let maxOffset: CGFloat
    }

    @Environment(BottomChromeState.self) private var chrome: BottomChromeState?
    @Environment(\.isActiveBottomChromeTab) private var isActiveTab

    // Reference box is allocated once and never reassigned, so scroll ticks cause zero SwiftUI
    // state invalidations or List/ScrollView re-layouts.
    @State private var box = ScrollTrackerBox()

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, newPhase in
                box.updatePhase(newPhase)
            }
            .onScrollGeometryChange(for: Metrics.self) { geo in
                // Quantize to whole points so sub-pixel momentum steps don't fire redundant callbacks.
                let offset = (geo.contentOffset.y + geo.contentInsets.top).rounded()
                let maxOffset = max(0, geo.contentSize.height - geo.containerSize.height + geo.contentInsets.top + geo.contentInsets.bottom).rounded()
                return Metrics(offset: offset, maxOffset: maxOffset)
            } action: { _, next in
                guard isActiveTab, let chrome else {
                    box.lastOffset = next.offset
                    box.accumulator = 0
                    return
                }
                if let target = box.nextCollapseState(
                    offset: next.offset,
                    maxOffset: next.maxOffset,
                    currentlyCollapsed: chrome.isCollapsed
                ) {
                    chrome.setCollapsed(target)
                }
            }
            .onChange(of: isActiveTab) { _, active in
                if !active { box.reset() }
            }
    }
}

struct TabScrollBottomClearance: ViewModifier {
    var minimumClearance: CGFloat = 28
    @Environment(PlayerController.self) private var player: PlayerController?
    @State private var reportedBottom: CGFloat = 0
    @State private var isLandscape = false

    func body(content: Content) -> some View {
        let playing = player?.currentSong != nil
        let targetFloor: CGFloat = playing ? 150 : 92
        let margin: CGFloat = isLandscape
            ? minimumClearance
            : max(minimumClearance, targetFloor - reportedBottom)
        content
            .softBottomScrollEdge()
            .trackBottomChromeScroll()
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { reportedBottom = $0 }
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height && $0.size.width >= 600 } action: { isLandscape = $0 }
            .contentMargins(.bottom, margin, for: .scrollContent)
    }
}
