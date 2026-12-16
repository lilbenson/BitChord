import BitChordCore
import Lyrics
import SwiftUI

/// What one provider row says and whether it can be tapped (LyricsProviderRow's rules).
struct LyricsProviderRowState: Equatable {
    enum Mark: Equatable {
        case spinner
        case check
        case cross
        case search
    }

    let source: LyricsSource
    let state: LyricsProviderState
    let current: Bool

    /// A running automatic request can still be picked — it's applied when that call completes —
    /// but the current provider and a known miss can't.
    var enabled: Bool { !current && state != .notFound }

    var status: String {
        if current { return L10n.lyricsProviderCurrent }
        switch state {
        case .found: return L10n.lyricsProviderFound
        case .notFound: return L10n.lyricsProviderNotFound
        case .fetching: return L10n.lyricsProviderFetching
        case .notFetched: return L10n.lyricsProviderNotFetched
        }
    }

    var mark: Mark {
        if state == .fetching { return .spinner }
        if current || state == .found { return .check }
        if state == .notFound { return .cross }
        return .search
    }

    /// Every provider, in the listener's saved priority order, then any the order doesn't name.
    static func orderedSources(_ savedOrder: [LyricsSource]) -> [LyricsSource] {
        savedOrder + LyricsSource.allCases.filter { !savedOrder.contains($0) }
    }
}

/// The picker behind "Change" on the lyrics status line (ports ui/player/LyricsProviderSheet.kt):
/// every provider with where it stands for this track. A provider the automatic lookup already
/// found switches at once and closes the sheet; one not yet asked is asked now, and the sheet
/// closes when its lyrics arrive; a miss can't be asked twice.
///
/// A player drawer on Android, so dark over the player whatever the app theme; the system sheet
/// supplies the handle and the drag to dismiss.
struct LyricsProviderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var injectedSession: LyricsSession?
    /// Only reached when nothing injected the player's session: every row then reads "not
    /// fetched" and taps are inert, since there is no track to look up.
    @State private var detachedSession = LyricsSession()
    @State private var requested: LyricsSource?
    /// 19 sp on Android, so it grows with the reader's text size like the rows under it.
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19

    private var session: LyricsSession { injectedSession ?? detachedSession }

    var body: some View {
        let offsetMs = settings.lyricsOffsetMs
        let canDecrease = LyricsOffset.canDecrease(offsetMs)
        let canIncrease = LyricsOffset.canIncrease(offsetMs)
        let canReset = offsetMs != 0
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L10n.chooseLyricsProvider)
                    .font(.system(size: titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button {
                    Haptics.shared.play(.select)
                    requested = nil
                    session.reload()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                        Text("重新搜尋")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white.opacity(session.hasTrack ? 0.92 : 0.4))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!session.hasTrack)
                .accessibilityIdentifier("lyricsProvider.research")
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 12) {
                    VStack(spacing: 10) {
                        HStack {
                            Label("時間軸微調", systemImage: "timer")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.88))
                            Spacer()
                            Text(LyricsOffset.formatted(offsetMs, locale: LanguageBundle.locale))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(canReset ? Color.accentColor : .white.opacity(0.65))
                                .contentTransition(.numericText(value: Double(offsetMs)))
                                .animation(.snappy, value: offsetMs)
                        }
                        HStack(spacing: 8) {
                            LyricsOffsetQuickButton(title: "-0.5s", enabled: canDecrease) {
                                Haptics.shared.play(.select)
                                settings.lyricsOffsetMs = LyricsOffset.clamp(settings.lyricsOffsetMs - 500)
                            }
                            LyricsOffsetQuickButton(title: "重置", enabled: canReset, prominent: canReset) {
                                Haptics.shared.play(.tap)
                                settings.lyricsOffsetMs = 0
                            }
                            LyricsOffsetQuickButton(title: "+0.5s", enabled: canIncrease) {
                                Haptics.shared.play(.select)
                                settings.lyricsOffsetMs = LyricsOffset.clamp(settings.lyricsOffsetMs + 500)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white.opacity(0.1), lineWidth: 0.75)
                    )

                    VStack(spacing: 6) {
                        ForEach(LyricsProviderRowState.orderedSources(settings.lyricsSourceOrder), id: \.self) { source in
                            let row = LyricsProviderRowState(
                                source: source,
                                state: session.providerStates[source] ?? .notFetched,
                                current: source == session.source
                            )
                            LyricsProviderRow(row: row) { select(row) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: 640)
        .environment(\.colorScheme, .dark)
        .presentationDragIndicator(.visible)
        .presentationBackground { PlayerDrawerBackground() }
        .onChange(of: session.source) { _, source in
            if let requested, source == requested { dismiss() }
        }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.providerSheet")
    }

    private func select(_ row: LyricsProviderRowState) {
        let wasFound = row.state == .found
        requested = row.source
        session.selectProvider(row.source)
        if wasFound { dismiss() }
    }
}

private struct LyricsOffsetQuickButton: View {
    let title: String
    let enabled: Bool
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(enabled ? 0.94 : 0.34))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    (prominent ? Color.accentColor.opacity(0.32) : Color.white.opacity(enabled ? 0.12 : 0.05)),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct LyricsProviderRow: View {
    let row: LyricsProviderRowState
    let action: () -> Void

    var body: some View {
        Button {
            // Not `.disabled`: that would wash the row out on top of the row's own alphas.
            guard row.enabled else { return }
            Haptics.shared.play(.select)
            action()
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    Circle().fill(.white.opacity(row.current ? 0.16 : 0.08))
                    switch row.mark {
                    case .spinner:
                        ProgressView().controlSize(.small).tint(.white.opacity(0.8))
                    case .check:
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(row.current ? 1 : 0.75))
                    case .cross:
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                    case .search:
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.source.label)
                        .font(.body.weight(row.current ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(row.current ? 1 : 0.85))
                        .lineLimit(1)
                    Text(row.status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(row.current ? 0.7 : 0.5))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.white.opacity(row.current ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityRemoveTraits(row.enabled ? [] : .isButton)
        .accessibilityAddTraits(row.current ? .isSelected : [])
        .accessibilityIdentifier("lyricsProvider.\(row.source.rawValue)")
    }
}
