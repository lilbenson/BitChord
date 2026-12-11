import BitChordCore
import SwiftUI
import UIKit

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
/// Uses a 16-stop cubic ease-in curve across 176/248 pt anchored to the physical screen bottom
/// so the lead-in stays invisible while calming busy artwork behind the Liquid Glass chrome.
struct BottomFadeScrim: View {
    var withMiniPlayer: Bool = false
    var pageColor: Color = Color(.systemBackground)

    private static let fadeBase: CGFloat = 176
    private static let fadeWithMiniPlayer: CGFloat = 248
    private static let stopCount = 16

    private var scrimHeight: CGFloat {
        withMiniPlayer ? Self.fadeWithMiniPlayer : Self.fadeBase
    }

    var body: some View {
        let stops = (0..<Self.stopCount).map { i in
            let t = Double(i) / Double(Self.stopCount - 1)
            return Gradient.Stop(color: pageColor.opacity(t * t * t * 0.96), location: t)
        }
        LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: scrimHeight)
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.22), value: withMiniPlayer)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Fades content out under the status bar (TopFadeBlur.kt).
struct TopFadeScrim: View {
    var height: CGFloat = 60

    var body: some View {
        LinearGradient(
            colors: [Color(.systemBackground).opacity(0.55), Color(.systemBackground).opacity(0)],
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

private struct ToastCapsuleModifier: ViewModifier {
    var reduceBlur: Bool = false

    func body(content: Content) -> some View {
        let pill = Capsule(style: .continuous)
        content
            .background {
                if reduceBlur {
                    pill.fill(Color(.secondarySystemBackground))
                } else if #available(iOS 26.0, *) {
                    pill.fill(Color.clear)
                        .glassEffect(.regular, in: pill)
                } else {
                    pill.fill(.thinMaterial)
                }
            }
            .overlay {
                if reduceBlur {
                    pill.strokeBorder(AppTheme.glassEdgeColor, lineWidth: 0.5)
                } else if #unavailable(iOS 26.0) {
                    pill.strokeBorder(AppTheme.glassEdgeColor, lineWidth: 0.5)
                }
            }
    }
}

/// The toast a queue action leaves above the mini player (QueueActionNotice.kt): "Song added to
/// queue", "Only the host can do that". It clears itself after a moment.
struct QueueNoticeView: View {
    let notice: QueueNotice
    var reduceBlur: Bool = false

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
        .modifier(ToastCapsuleModifier(reduceBlur: reduceBlur))
        .accessibilityIdentifier("queueNotice")
    }
}

/// Tappable floating toast notifying the user when a newer BitChord release is available.
struct UpdateToastView: View {
    let version: String
    var reduceBlur: Bool = false
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                Text("New update v\(version)")
                    .lineLimit(1)
                Text("Update")
                    .font(AppTheme.Typeface.labelSmall.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.primary.opacity(0.14), in: Capsule(style: .continuous))
            }
            .font(AppTheme.Typeface.bodySmall.weight(.semibold))
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .modifier(ToastCapsuleModifier(reduceBlur: reduceBlur))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("updateNoticeToast")
    }
}

/// Floating auto-dismissing toast for new GitHub releases; tapping opens Check for Updates.
struct UpdateToastOverlay: View {
    let bottomPadding: CGFloat
    let onTap: () -> Void
    @Environment(AppSettings.self) private var settings

    private let updater = AppUpdateService.shared

    var body: some View {
        Group {
            if let version = updater.activeToastVersion {
                UpdateToastView(version: version, reduceBlur: settings.reduceDynamicBlur, onTap: onTap)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, bottomPadding)
                    .task(id: version) {
                        do {
                            try await Task.sleep(for: .seconds(5.0))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled, updater.activeToastVersion == version else { return }
                        withAnimation(.easeOut(duration: 0.25)) {
                            updater.dismissToast()
                        }
                    }
            }
        }
        .animation(.spring(duration: 0.3), value: updater.activeToastVersion)
        .animation(.spring(duration: 0.3), value: bottomPadding)
    }
}

/// Floating auto-dismissing toast for queue and playlist feedback across tabs and Now Playing.
struct QueueNoticeOverlay: View {
    let bottomPadding: CGFloat
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Group {
            if let notice = player.notice {
                QueueNoticeView(notice: notice, reduceBlur: settings.reduceDynamicBlur)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, bottomPadding)
                    .task(id: notice.id) {
                        do {
                            try await Task.sleep(for: .seconds(2.5))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled, player.notice?.id == notice.id else { return }
                        withAnimation(.easeOut(duration: 0.25)) { player.notice = nil }
                    }
            }
        }
        .allowsHitTesting(false)
        .animation(.spring(duration: 0.3), value: player.notice?.id)
        .animation(.spring(duration: 0.3), value: bottomPadding)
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

/// Real UIKit backdrop blur scrubbed to partial intensity so underlying colors shine through
/// cleanly without inheriting UIKit's opaque dark-mode grey system material tint.
struct ScrubbedBlurView: UIViewRepresentable {
    let style: UIBlurEffect.Style
    let intensity: CGFloat

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: nil)
        let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) {
            view.effect = UIBlurEffect(style: style)
        }
        animator.pausesOnCompletion = true
        animator.fractionComplete = intensity
        context.coordinator.animator = animator
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        context.coordinator.animator?.fractionComplete = intensity
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ view: UIVisualEffectView, coordinator: Coordinator) {
        coordinator.animator?.stopAnimation(true)
        coordinator.animator = nil
    }

    final class Coordinator {
        var animator: UIViewPropertyAnimator?
    }
}

/// Dark smoked translucent glass backdrop for player sheets (`Audio output`, `Audio Pipeline`,
/// `Listen together`), letting underlying artwork glow through instead of matte grey material.
struct PlayerSheetGlassBackdrop: View {
    var tintWash: Color? = nil
    var cornerRadius: CGFloat = 26

    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let fallbackCharcoal = Color(red: 0x14 / 255, green: 0x14 / 255, blue: 0x16 / 255)

    var body: some View {
        let reduceBlur = (settings?.reduceDynamicBlur ?? false) || reduceTransparency
        let blurIntensity: CGFloat = 0.45
        let topSmoke: Double = 0.15
        let midSmoke: Double = 0.28
        let bottomSmoke: Double = 0.45
        let topShape = UnevenRoundedRectangle(
            topLeadingRadius: cornerRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: cornerRadius,
            style: .continuous
        )

        ZStack {
            if reduceBlur {
                Self.fallbackCharcoal
                if let tintWash {
                    LinearGradient(
                        stops: [
                            .init(color: tintWash.opacity(0.18), location: 0),
                            .init(color: .clear, location: 0.72),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            } else {
                ScrubbedBlurView(style: .dark, intensity: blurIntensity)

                if let tintWash {
                    LinearGradient(
                        stops: [
                            .init(color: tintWash.opacity(0.22), location: 0),
                            .init(color: tintWash.opacity(0.10), location: 0.52),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(topSmoke), location: 0),
                        .init(color: Color.black.opacity(midSmoke), location: 0.45),
                        .init(color: Color.black.opacity(bottomSmoke), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .overlay {
            if !reduceBlur {
                topShape
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(0.26), location: 0),
                                .init(color: Color.white.opacity(0.06), location: 0.14),
                                .init(color: .clear, location: 0.35),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
                    .ignoresSafeArea()
            }
        }
        .accessibilityHidden(true)
    }
}

/// Reusable frosted dark/light glass surface with a subtle rim highlight for buttons, pills, and cards.
private struct LiquidGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    let reduceBlurOverride: Bool?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppSettings.self) private var settings: AppSettings?

    private var reduceBlur: Bool {
        (reduceBlurOverride ?? settings?.reduceDynamicBlur ?? false) || reduceTransparency
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let fallbackFill = tint ?? (dark ? Color(white: 0.13).opacity(0.92) : Color.black.opacity(0.06))
        let baseDarkFill = tint ?? Color(white: 0.10).opacity(0.72)
        let baseLightFill = tint ?? Color.white.opacity(0.55)
        let rimGradient = LinearGradient(
            stops: dark ? [
                .init(color: Color.white.opacity(0.16), location: 0),
                .init(color: Color.white.opacity(0.07), location: 0.50),
                .init(color: Color.white.opacity(0.10), location: 1),
            ] : [
                .init(color: Color.white.opacity(0.70), location: 0),
                .init(color: Color.black.opacity(0.08), location: 0.55),
                .init(color: Color.black.opacity(0.12), location: 1),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        if reduceBlur {
            content
                .background(fallbackFill, in: shape)
                .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.12) : AppTheme.glassEdgeColor, lineWidth: 0.6))
        } else if #available(iOS 26.0, *) {
            let glassTint = dark ? Color.black.opacity(0.45) : Color.white.opacity(0.28)
            content
                .background {
                    shape.fill(dark ? baseDarkFill : baseLightFill)
                }
                .glassEffect(
                    (interactive ? Glass.clear.interactive() : .clear).tint(glassTint),
                    in: shape
                )
                .overlay(shape.strokeBorder(rimGradient, lineWidth: 0.65))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background {
                    shape.fill(dark ? baseDarkFill : baseLightFill)
                }
                .overlay(shape.strokeBorder(rimGradient, lineWidth: 0.65))
        }
    }
}

extension View {
    /// Applies interactive iOS Liquid Glass styling with specular rim highlight and material fallback.
    func liquidGlassSurface<S: InsettableShape>(
        in shape: S,
        interactive: Bool = true,
        tint: Color? = nil,
        reduceBlur: Bool? = nil
    ) -> some View {
        modifier(LiquidGlassSurface(shape: shape, interactive: interactive, tint: tint, reduceBlurOverride: reduceBlur))
    }
}

extension View {
    /// Apple Music's top edge: content scrolling under the status bar and floating chrome
    /// dissolves in a soft blur instead of hitting the hard dark shadow iOS 26 draws by
    /// default under a transparent navigation bar.
    @ViewBuilder
    func softTopScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}
