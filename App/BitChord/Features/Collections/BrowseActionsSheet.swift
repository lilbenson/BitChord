import BitChordCore
import CoreImage
import PlaybackQueue
import SwiftUI
import UIKit

/// The album or playlist menu (ports ui/components/BrowseActionsSheet.kt, with the callbacks
/// MainActivity.kt wires into it).
///
/// Opened by holding a card anywhere, or from a release page's own More circle. From a card: Play,
/// Shuffle, Play next, Add to queue, Download all, Open, Share, Pin; from the page itself Play,
/// Shuffle and Open are the buttons beside the one that opened it, so they are left off. The
/// account's own playlists add Rename (a panel in place) and Delete (asked a second time, in place:
/// the one loss in the app a second tap can't undo); a release downloaded whole adds Delete download.
/// Every row closes the menu first — the tracks may still have to be fetched.
struct BrowseActionsSheet: View {
    let item: BrowseItem
    var showsHeader: Bool = true
    var embeddedInOverlay: Bool = false

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var confirmingDelete = false
    @State private var confirmingDeleteDownload = false
    @State private var resolvingPlaylists = false
    @State private var playlistFetchTask: Task<Void, Never>?

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }

    /// The page's own rows, when the page's More circle opened this (see
    /// ``CollectionsStore/pageMenuContext``).
    private var context: [Song]? {
        guard let pending = store.pageMenuContext, pending.browseId == item.browseId else { return nil }
        return pending.songs
    }

    /// False when opened from the page it would navigate to (BrowseTarget's `fromCard`).
    private var fromCard: Bool { context == nil }
    private var songs: [Song] { context ?? [] }
    private var remote: Bool { !LocalBrowseID.isLocal(item.browseId) }
    /// Whose playlist this is, read live: only a playlist the account made can be renamed or deleted,
    /// and the answer for a card arrives after the sheet is up.
    private var playlist: UserPlaylist? {
        store.service.isSignedIn ? store.editablePlaylist(item.browseId) : nil
    }
    private var pinnableId: String? { item.type == .playlist ? item.browseId : nil }
    private var downloadId: String? { store.service.downloadRecordId(for: item.browseId) }

    init(item: BrowseItem, showsHeader: Bool = true, embeddedInOverlay: Bool = false) {
        self.item = item
        self.showsHeader = showsHeader
        self.embeddedInOverlay = embeddedInOverlay
    }

    var body: some View {
        Group {
            if renaming, let playlist {
                RenamePlaylistForm(playlist: playlist, onBack: { renaming = false }) { name in
                    close()
                    Task { await store.renamePlaylist(playlist, to: name) }
                }
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) { rows }
                        .padding(.top, embeddedInOverlay ? 6 : 12)
                        .padding(.bottom, embeddedInOverlay ? 6 : 24)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .presentationDragIndicator(.visible)
        .onDisappear {
            playlistFetchTask?.cancel()
            playlistFetchTask = nil
            store.pageMenuContext = nil
        }
        .task(id: item.browseId) {
            await store.loadPlaylistsIfNeeded()
            await store.resolvePlaylistOwnership(item.browseId)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.browseActions")
        .inAppLayoutDirection()
    }

    @ViewBuilder
    private var rows: some View {
        if showsHeader {
            BrowseSheetHeader(item: item, songCount: songs.count)
            SheetDivider()
        }
        if fromCard {
            SheetActionRow(symbol: AppSymbol.play, label: L10n.play, identifier: "browseActions.play") {
                act { player.play($0, startAt: 0, source: source) }
            }
            SheetActionRow(symbol: AppSymbol.shuffle, label: L10n.shuffle, identifier: "browseActions.shuffle") {
                // Shuffle goes on before the queue is built, so it is built shuffled.
                act { player.shufflePlay($0, source: source) }
            }
            if embeddedInOverlay { overlayDivider }
        }
        SheetActionRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "browseActions.playNext") {
            act { player.playNext($0) }
        }
        SheetActionRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "browseActions.addToQueue") {
            act { player.addToQueue($0) }
        }
        if embeddedInOverlay { overlayDivider }
        if remote, item.type == .album || item.type == .playlist {
            addToPlaylistRow
        }
        if remote {
            downloadAllRow
        }
        if remote, item.type == .playlist {
            autoSyncRow
        }
        if embeddedInOverlay { overlayDivider }
        if fromCard {
            SheetActionRow(symbol: AppSymbol.chevronRight, label: DetailText.openLabel(of: item.type), identifier: "browseActions.open") {
                close()
                model.router.open(AppRoute.item(item))
            }
        }
        if remote, item.type == .album || item.type == .playlist, let url = DetailText.shareURL(browseId: item.browseId, type: item.type) {
            ShareLink(item: url, subject: Text(item.title)) {
                SheetActionRowLabel(symbol: AppSymbol.share, label: L10n.share)
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityIdentifier("browseActions.share")
        }
        if let pinnableId {
            let pinned = settings.pinnedPlaylists.contains(pinnableId)
            SheetActionRow(symbol: pinned ? "pin.slash" : AppSymbol.pin, label: pinned ? L10n.unpin : L10n.pin, identifier: "browseActions.pin") {
                // Pinning touches only this device's Library order, never the account. Past the cap
                // it is refused rather than evicting a pin made on purpose.
                let nowPinned = settings.togglePinnedPlaylist(pinnableId)
                if !nowPinned && !pinned {
                    player.notice = QueueNotice(message: L10n.pinnedPlaylistLimit(AppSettings.maxPinnedPlaylists), symbol: AppSymbol.pin)
                }
                close()
            }
        }
        // Edit (rename, multi-select delete, drag reorder, add songs) is only for playlists
        // the account owns; other playlists keep no edit entry.
        if playlist != nil {
            SheetActionRow(symbol: "pencil.and.list.clipboard", label: "Edit", identifier: "browseActions.edit") {
                settings.setDetailSongSort(.default, for: item.browseId)
                close()
                model.router.presentAfterTransition(.reorderPlaylist(item))
            }
        }
        if playlist != nil {
            SheetActionRow(symbol: "pencil", label: L10n.rename, identifier: "browseActions.rename") { renaming = true }
            if confirmingDelete {
                SheetActionRow(symbol: "trash.fill", label: L10n.deletePlaylistConfirmation(item.title), tint: .red,
                               identifier: "browseActions.confirmDelete") {
                    guard let playlist else { return }
                    close()
                    Task { await store.deletePlaylist(playlist) }
                }
            } else {
                SheetActionRow(symbol: "trash", label: L10n.deletePlaylist, identifier: "browseActions.delete") {
                    withAnimation { confirmingDelete = true }
                }
            }
        }
        if let downloadId {
            if confirmingDeleteDownload {
                SheetActionRow(symbol: "trash.fill", label: L10n.deleteDownloadConfirmation(item.title), tint: .red,
                               identifier: "browseActions.confirmDeleteDownload") {
                    close()
                    store.service.deleteDownloadedCollection(downloadId)
                }
            } else {
                SheetActionRow(symbol: "trash", label: L10n.deleteDownload, identifier: "browseActions.deleteDownload") {
                    withAnimation { confirmingDeleteDownload = true }
                }
            }
        }
    }

    private var overlayDivider: some View {
        SheetDivider(color: Color.primary.opacity(0.09), vertical: 3)
            .padding(.horizontal, 18)
    }

    private var addToPlaylistRow: some View {
        Button {
            openPlaylistPicker()
        } label: {
            SheetActionRowLabel(
                symbol: AppSymbol.playlistAdd,
                label: L10n.addToPlaylist,
                enabled: !resolvingPlaylists,
                trailing: resolvingPlaylists ? AnyView(ProgressView().controlSize(.small)) : nil
            )
        }
        .buttonStyle(SheetRowButtonStyle())
        .disabled(resolvingPlaylists)
        .accessibilityIdentifier("browseActions.addToPlaylist")
    }

    private func openPlaylistPicker() {
        let known = songs
        playlistFetchTask?.cancel()
        resolvingPlaylists = true
        playlistFetchTask = Task {
            let outcome = await store.songs(for: item, known: known)
            guard !Task.isCancelled else { return }
            resolvingPlaylists = false
            switch outcome {
            case .success(let tracks):
                model.router.present(.playlistPicker(tracks))
            case .failure(let error):
                close()
                store.notify(error.text, AppSymbol.error)
            }
        }
    }

    /// Says which of the three it is — this is where a release is downloaded from, and a menu that
    /// can't say "already on the device" leaves the question open. The tap is live in every state:
    /// the queue leaves a saved, queued or running track alone.
    private var downloadAllRow: some View {
        let service = store.service
        let waiting = service.releaseIsDownloading(item.browseId)
        // Every one of its tracks saved; unknown (not "no") for a card whose page was never opened.
        let downloaded = !waiting && !songs.isEmpty && songs.allSatisfy { service.isDownloaded($0.videoId) }
        return SheetActionRow(
            symbol: waiting ? AppSymbol.clock : downloaded ? AppSymbol.check : AppSymbol.download,
            label: L10n.downloadAll,
            value: waiting ? L10n.downloading : downloaded ? L10n.downloaded : nil,
            identifier: "browseActions.downloadAll"
        ) {
            act { store.downloadAll($0, item: item) }
        }
    }

    private var autoSyncRow: some View {
        let synced = settings.autoSyncPlaylists && settings.isPlaylistSynced(item.browseId)
        return SheetActionRow(
            symbol: "arrow.triangle.2.circlepath",
            label: "Auto-sync playlist",
            value: synced ? "On" : L10n.off,
            tint: synced ? Color.accentColor : nil,
            identifier: "browseActions.autoSync"
        ) {
            Haptics.shared.play(synced ? .toggleOff : .toggleOn)
            if synced {
                settings.setPlaylistSynced(item.browseId, synced: false)
            } else {
                settings.autoSyncPlaylists = true
                settings.setPlaylistSynced(item.browseId, synced: true)
            }
            close()
        }
    }

    private var source: QueueSource {
        QueueSource(title: item.title, type: .browse, id: item.browseId)
    }

    /// Closes the menu, then hands `action` the release's tracks (fetched first for a card).
    private func act(_ action: @escaping ([Song]) -> Void) {
        let known = songs
        close()
        Task {
            switch await store.songs(for: item, known: known) {
            case .success(let tracks): action(tracks)
            case .failure(let error): store.notify(error.text, AppSymbol.error)
            }
        }
    }

    private func close() {
        model.router.dismissSheet()
        dismiss()
    }
}

/// Which release the sheet is about: the same row the card was (BrowseActionsSheet.kt's
/// BrowseSheetHeader). A card with no subtitle says what kind of thing it is, or failing that how
/// many tracks it has.
struct BrowseSheetHeader: View {
    let item: BrowseItem
    let songCount: Int

    var body: some View {
        HStack(spacing: 14) {
            ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: item.type == .artist ? 26 : AppTheme.artCorner)
                .artworkFrame(52, cornerRadius: item.type == .artist ? 26 : AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(CollectionsType.title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var subtitle: String {
        if !item.subtitle.isEmpty { return item.subtitle }
        if let noun = DetailText.label(of: item.type) { return noun.capitalized(with: LanguageBundle.locale) }
        return songCount > 0 ? L10n.songCountPlural(songCount) : ""
    }
}

/// Captures a single downscaled, dark-toned blur snapshot of the key window so the context
/// menu animates against true-black smoked backdrop blur with zero per-frame blur overhead or grey wash.
@MainActor
enum OverlayBackdropRenderer {
    struct CapturedBackdrop {
        let image: UIImage
        let canvasSize: CGSize
    }

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func captureBlurredBackdrop(dark: Bool) -> UIImage? {
        captureBlurred(dark: dark, blurRadius: 11.0)?.image
    }

    static func captureBlurred(dark: Bool, blurRadius: CGFloat = 11.0, saturation: CGFloat? = nil) -> CapturedBackdrop? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first else {
            return nil
        }
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale: CGFloat = 0.35
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let raw = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        guard let input = CIImage(image: raw) else {
            return CapturedBackdrop(image: raw, canvasSize: bounds.size)
        }

        var current = input
        if let controls = CIFilter(name: "CIColorControls") {
            controls.setValue(current, forKey: kCIInputImageKey)
            controls.setValue(saturation ?? (dark ? 1.35 : 1.15), forKey: kCIInputSaturationKey)
            controls.setValue(dark ? -0.02 : 0.0, forKey: kCIInputBrightnessKey)
            controls.setValue(dark ? 1.06 : 1.0, forKey: kCIInputContrastKey)
            if let out = controls.outputImage { current = out }
        }

        let clamped = current.clampedToExtent()
        guard let blur = CIFilter(name: "CIGaussianBlur") else {
            return CapturedBackdrop(image: raw, canvasSize: bounds.size)
        }
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(blurRadius, forKey: kCIInputRadiusKey)
        guard let blurred = blur.outputImage?.cropped(to: input.extent),
              let cgImage = ciContext.createCGImage(blurred, from: input.extent) else {
            return CapturedBackdrop(image: raw, canvasSize: bounds.size)
        }
        let image = UIImage(cgImage: cgImage, scale: scale, orientation: raw.imageOrientation)
        return CapturedBackdrop(image: image, canvasSize: bounds.size)
    }
}

final class MenuFrameBox {
    var rect: CGRect = .zero
}

/// Button that captures its screen frame and arms `AppRouter` immediately before running `action`.
struct MenuAnchorButton<Label: View>: View {
    var showsPreviewCard: Bool = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @Environment(AppRouter.self) private var router: AppRouter?
    @State private var frameBox = MenuFrameBox()

    var body: some View {
        Button {
            router?.armMenuSourceFrame(frameBox.rect, showsPreviewCard: showsPreviewCard)
            action()
        } label: {
            label()
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            frameBox.rect = rect
        }
    }
}

/// Squeeze-on-hold + anchor frame capture for cards and rows that open `FrostedBrowseMenuOverlay` or `FrostedSongMenuOverlay`.
struct HeldContextTriggerModifier: ViewModifier {
    var enabled: Bool = true
    var showsPreviewCard: Bool = true
    var squeezeScale: CGFloat = 0.94
    let onTap: () -> Void
    let onHold: (() -> Void)?

    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pressing = false
    @State private var frameBox = MenuFrameBox()

    func body(content: Content) -> some View {
        let reduceMotion = (settings?.reduceAnimation ?? false) || systemReduceMotion
        let squeezeActive = pressing && enabled && onHold != nil && !reduceMotion
        content
            .contentShape(Rectangle())
            .scaleEffect(squeezeActive ? squeezeScale : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: pressing)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                frameBox.rect = rect
            }
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.38, perform: {
                guard enabled, let onHold else { return }
                pressing = false
                router?.armMenuSourceFrame(frameBox.rect, showsPreviewCard: showsPreviewCard)
                onHold()
            }, onPressingChanged: { isPressing in
                guard enabled, onHold != nil else {
                    if pressing { pressing = false }
                    return
                }
                pressing = isPressing
            })
    }
}

extension View {
    /// Tap opens a card or row; holding squeezes with a soft spring, records its global frame
    /// for a context menu overlay, and invokes `onHold`.
    func heldContextTrigger(
        enabled: Bool = true,
        showsPreviewCard: Bool = true,
        squeezeScale: CGFloat = 0.94,
        onTap: @escaping () -> Void,
        onHold: (() -> Void)?
    ) -> some View {
        modifier(
            HeldContextTriggerModifier(
                enabled: enabled,
                showsPreviewCard: showsPreviewCard,
                squeezeScale: squeezeScale,
                onTap: onTap,
                onHold: onHold
            )
        )
    }
}

/// Full-screen smoked-glass context overlay for holding a card or opening a release menu
/// (ports `HeldContextMenu` + `IosMenu` on Android with true-dark blur and bounce spring motion).
struct FrostedBrowseMenuOverlay: View {
    let item: BrowseItem
    var sourceFrame: CGRect? = nil
    var backdropSnapshot: UIImage? = nil
    var isExpanded: Bool = true
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var measuredCardSize: CGSize = .zero
    @State private var measuredMenuSize: CGSize = .zero

    private static let signatureStationTitles: Set<String> = [
        "my supermix", "discover mix", "new release mix", "replay mix", "archive mix", "liked music",
    ]

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }
    private var isFromCard: Bool {
        guard let pending = store.pageMenuContext else { return true }
        return pending.browseId != item.browseId
    }
    private var isSignatureStation: Bool {
        Self.signatureStationTitles.contains(item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var body: some View {
        let dark = colorScheme == .dark
        let reduceBlur = settings.reduceDynamicBlur
        GeometryReader { proxy in
            let overlayGlobal = proxy.frame(in: .global)
            let localAnchor = sourceFrame.flatMap { rect -> CGRect? in
                guard !rect.isEmpty else { return nil }
                return CGRect(
                    x: rect.minX - overlayGlobal.minX,
                    y: rect.minY - overlayGlobal.minY,
                    width: rect.width,
                    height: rect.height
                )
            }
            let layout = FrostedMenuPlacement.compute(
                containerSize: proxy.size,
                safeInsets: proxy.safeAreaInsets,
                anchor: localAnchor,
                hasCard: isFromCard,
                isStation: isSignatureStation,
                measuredCard: measuredCardSize,
                measuredMenu: measuredMenuSize
            )

            ZStack(alignment: .topLeading) {
                backdrop(size: proxy.size, dark: dark, reduceBlur: reduceBlur)
                    .contentShape(Rectangle())
                    .onTapGesture { dismissOverlay() }

                if isFromCard {
                    let initialCardScale: CGFloat = localAnchor != nil ? 0.94 : 0.84
                    cardPreview(dark: dark, reduceBlur: reduceBlur, stationSide: layout.stationSide, maxWidth: layout.menuWidth)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            if size.width > 0, size.height > 0 { measuredCardSize = size }
                        }
                        .scaleEffect(isExpanded || reduceMotion ? 1.0 : initialCardScale, anchor: .center)
                        .opacity(isExpanded ? 1 : 0)
                        .offset(
                            x: isExpanded || reduceMotion ? 0 : layout.travelDx,
                            y: isExpanded || reduceMotion ? 0 : layout.travelDy
                        )
                        .position(x: layout.cardCenterX, y: layout.cardCenterY)
                }

                menuPanel(dark: dark, reduceBlur: reduceBlur, width: layout.menuWidth, maxHeight: layout.maxMenuHeight)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        if size.width > 0, size.height > 0 { measuredMenuSize = size }
                    }
                    .scaleEffect(
                        isExpanded || reduceMotion ? 1.0 : 0.56,
                        anchor: UnitPoint(x: layout.alignEnd ? 1 : 0, y: layout.menuBelow ? 0 : 1)
                    )
                    .opacity(isExpanded ? 1 : 0)
                    .offset(
                        x: isExpanded || reduceMotion ? 0 : layout.travelDx,
                        y: isExpanded || reduceMotion ? 0 : layout.travelDy
                    )
                    .position(x: layout.menuCenterX, y: layout.menuCenterY)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .inAppLayoutDirection()
        .accessibilityAction(.escape) { dismissOverlay() }
    }

    @ViewBuilder
    private func backdrop(size: CGSize, dark: Bool, reduceBlur: Bool) -> some View {
        ZStack {
            if let backdropSnapshot, !reduceBlur {
                Color(dark ? .black : .white)
                Image(uiImage: backdropSnapshot)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .scaleEffect(isExpanded && !reduceMotion ? 0.985 : 1.0)
                Color.black.opacity(dark ? 0.42 : 0.14)
            } else {
                Color.black.opacity(reduceBlur ? (dark ? 0.72 : 0.42) : (dark ? 0.68 : 0.34))
            }
        }
        .opacity(isExpanded ? 1 : 0)
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func cardPreview(dark: Bool, reduceBlur: Bool, stationSide: CGFloat, maxWidth: CGFloat) -> some View {
        let plateShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
        Button {
            dismissOverlay()
            router.open(AppRoute.item(item))
        } label: {
            if isSignatureStation {
                stationPreview(side: stationSide)
                    .padding(6)
                    .background { smokedGlassSurface(shape: plateShape, dark: dark, reduceBlur: reduceBlur) }
                    .clipShape(plateShape)
                    .overlay(plateShape.strokeBorder(rimColor, lineWidth: 0.65))
            } else {
                releasePreview(shape: plateShape, dark: dark, reduceBlur: reduceBlur, maxWidth: maxWidth)
            }
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.46), radius: 22, y: 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title)
    }

    private func stationPreview(side: CGFloat) -> some View {
        let tileShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Color(.secondarySystemFill)
            .frame(width: side, height: side)
            .overlay {
                ArtworkImage(item.thumbnailUrl, pixels: 48, cornerRadius: 0)
                    .scaleEffect(1.5)
                    .blur(radius: 24, opaque: true)
                    .clipped()
            }
            .overlay { Color.black.opacity(0.18) }
            .overlay {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    WaveMark(height: side * 0.27, tint: .white)
                    Spacer(minLength: 0)
                    Text(item.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 9)
                }
            }
            .clipShape(tileShape)
    }

    private func releasePreview(shape: RoundedRectangle, dark: Bool, reduceBlur: Bool, maxWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.card, cornerRadius: 10)
                .artworkFrame(72, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(CollectionsType.title)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(10)
        .frame(width: maxWidth, alignment: .leading)
        .background { smokedGlassSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
        .clipShape(shape)
        .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 0.65))
    }

    private func menuPanel(dark: Bool, reduceBlur: Bool, width: CGFloat, maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let rimColor = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)

        return BrowseActionsSheet(item: item, showsHeader: false, embeddedInOverlay: true)
            .frame(width: width)
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .background { smokedGlassSurface(shape: shape, dark: dark, reduceBlur: reduceBlur) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rimColor, lineWidth: 0.65))
            .shadow(color: .black.opacity(0.48), radius: 26, y: 14)
    }

    @ViewBuilder
    private func smokedGlassSurface(shape: RoundedRectangle, dark: Bool, reduceBlur: Bool) -> some View {
        FrostedMenuSurface(shape: shape, dark: dark, reduceBlur: reduceBlur)
    }

    private func dismissOverlay() {
        if let onDismiss {
            onDismiss()
        } else {
            router.dismissSheet()
        }
    }
}

/// Smoked dark/light glass plate shared by floating browse and song context menus.
struct FrostedMenuSurface: View {
    let shape: RoundedRectangle
    let dark: Bool
    let reduceBlur: Bool

    var body: some View {
        let baseFill: Color = if dark {
            Color.black.opacity(reduceBlur ? 0.90 : 0.48)
        } else {
            Color.white.opacity(reduceBlur ? 0.94 : 0.72)
        }
        if !reduceBlur, #available(iOS 26.0, *) {
            let tint = dark ? Color.black.opacity(0.46) : Color.white.opacity(0.32)
            shape
                .fill(baseFill)
                .glassEffect(.clear.tint(tint), in: shape)
        } else {
            shape.fill(baseFill)
        }
    }
}

struct FrostedMenuPlacement {
    let stationSide: CGFloat
    let menuWidth: CGFloat
    let maxMenuHeight: CGFloat
    let cardCenterX: CGFloat
    let cardCenterY: CGFloat
    let menuCenterX: CGFloat
    let menuCenterY: CGFloat
    let alignEnd: Bool
    let menuBelow: Bool
    let travelDx: CGFloat
    let travelDy: CGFloat

    static func compute(
        containerSize: CGSize,
        safeInsets: EdgeInsets,
        anchor: CGRect?,
        hasCard: Bool,
        isStation: Bool,
        measuredCard: CGSize,
        measuredMenu: CGSize,
        preferredMenuWidth: CGFloat = 268
    ) -> FrostedMenuPlacement {
        let width = max(containerSize.width, 320)
        let height = max(containerSize.height, 480)
        let margin: CGFloat = 16
        let gap: CGFloat = 10
        let safeTop = safeInsets.top + 10
        let safeBottom = height - safeInsets.bottom - 10
        let menuWidth = min(preferredMenuWidth, max(236, width - margin * 2))

        let stationSide: CGFloat = if isStation, let anchor, anchor.width >= 88 {
            min(148, max(108, anchor.width))
        } else {
            118
        }
        let fallbackCard = isStation
            ? CGSize(width: stationSide + 12, height: stationSide + 12)
            : CGSize(width: menuWidth, height: 92)
        let cardSize = measuredCard.width > 0 && measuredCard.height > 0 ? measuredCard : fallbackCard
        let maxMenuHeight = max(220, safeBottom - safeTop - (hasCard ? cardSize.height + gap : 0))
        let estMenuHeight = measuredMenu.height > 0 ? min(measuredMenu.height, maxMenuHeight) : min(420, maxMenuHeight)

        guard let anchor, !anchor.isEmpty else {
            let groupHeight = (hasCard ? cardSize.height + gap : 0) + estMenuHeight
            let startY = min(
                max(safeTop, (height - groupHeight) / 2),
                max(safeTop, safeBottom - groupHeight)
            )
            let groupLeading = max(margin, (width - menuWidth) / 2)
            let cardX = groupLeading + cardSize.width / 2
            let cardY = startY + cardSize.height / 2
            let menuY = (hasCard ? startY + cardSize.height + gap : startY) + estMenuHeight / 2
            return FrostedMenuPlacement(
                stationSide: stationSide,
                menuWidth: menuWidth,
                maxMenuHeight: maxMenuHeight,
                cardCenterX: cardX,
                cardCenterY: cardY,
                menuCenterX: groupLeading + menuWidth / 2,
                menuCenterY: menuY,
                alignEnd: false,
                menuBelow: true,
                travelDx: 0,
                travelDy: 14
            )
        }

        let cardLeft = min(
            max(margin, anchor.midX - cardSize.width / 2),
            max(margin, width - margin - cardSize.width)
        )
        let idealTop = min(
            max(safeTop, anchor.minY - (isStation ? 6 : 4)),
            max(safeTop, safeBottom - cardSize.height)
        )

        var cardTop = idealTop
        let menuBelow: Bool
        if !hasCard {
            let anchorAlignEnd = anchor.midX > width / 2
            let anchorBelow = anchor.midY < height / 2
            let rawLeft = anchorAlignEnd ? (anchor.maxX - menuWidth) : anchor.minX
            let anchoredMenuLeft = min(
                max(margin, rawLeft),
                max(margin, width - margin - menuWidth)
            )
            let anchoredMenuTop = anchorBelow
                ? min(max(safeTop, anchor.maxY + 8), max(safeTop, safeBottom - estMenuHeight))
                : max(safeTop, min(safeBottom - estMenuHeight, anchor.minY - 8 - estMenuHeight))
            return FrostedMenuPlacement(
                stationSide: stationSide,
                menuWidth: menuWidth,
                maxMenuHeight: maxMenuHeight,
                cardCenterX: width / 2,
                cardCenterY: height / 2,
                menuCenterX: anchoredMenuLeft + menuWidth / 2,
                menuCenterY: anchoredMenuTop + estMenuHeight / 2,
                alignEnd: anchorAlignEnd,
                menuBelow: anchorBelow,
                travelDx: 0,
                travelDy: 0
            )
        }
        if idealTop + cardSize.height + gap + estMenuHeight <= safeBottom {
            menuBelow = true
        } else if idealTop - gap - estMenuHeight >= safeTop {
            menuBelow = false
        } else {
            menuBelow = true
            cardTop = max(safeTop, safeBottom - estMenuHeight - gap - cardSize.height)
        }

        let cardCenterX = cardLeft + cardSize.width / 2
        let cardCenterY = cardTop + cardSize.height / 2
        let alignEnd = cardCenterX > width / 2
        let rawMenuLeft = alignEnd ? (cardLeft + cardSize.width - menuWidth) : cardLeft
        let menuLeft = min(
            max(margin, rawMenuLeft),
            max(margin, width - margin - menuWidth)
        )
        let menuTop = menuBelow ? (cardTop + cardSize.height + gap) : (cardTop - gap - estMenuHeight)

        return FrostedMenuPlacement(
            stationSide: stationSide,
            menuWidth: menuWidth,
            maxMenuHeight: maxMenuHeight,
            cardCenterX: cardCenterX,
            cardCenterY: cardCenterY,
            menuCenterX: menuLeft + menuWidth / 2,
            menuCenterY: menuTop + estMenuHeight / 2,
            alignEnd: alignEnd,
            menuBelow: menuBelow,
            travelDx: anchor.midX - cardCenterX,
            travelDy: anchor.midY - cardCenterY
        )
    }
}
