import BitChordCore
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
}

struct TabScrollBottomClearance: ViewModifier {
    var minimumClearance: CGFloat = 28
    @Environment(PlayerController.self) private var player: PlayerController?
    @State private var reportedBottom: CGFloat = 0
    @State private var isLandscape = false

    func body(content: Content) -> some View {
        let playing = player?.currentSong != nil
        let targetFloor: CGFloat = playing ? 168 : 112
        let margin: CGFloat = isLandscape
            ? minimumClearance
            : max(minimumClearance, targetFloor - reportedBottom)
        content
            .softBottomScrollEdge()
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { reportedBottom = $0 }
            .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height && $0.size.width >= 600 } action: { isLandscape = $0 }
            .contentMargins(.bottom, margin, for: .scrollContent)
    }
}
