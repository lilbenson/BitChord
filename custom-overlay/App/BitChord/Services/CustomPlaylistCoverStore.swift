import BitChordCore
import Observation
import PhotosUI
import SwiftUI
import UIKit

/// Persists user-chosen custom 1:1 JPEG playlist covers under
/// `Application Support/PlaylistCovers/<playlistId>.jpg` and exposes observable lookup helpers so
/// playlist headers, Library shelves, Home cards, and sheets refresh immediately on change.
@MainActor
@Observable
final class CustomPlaylistCoverStore {
    static let shared = CustomPlaylistCoverStore()

    private static let folderName = "PlaylistCovers"
    private static let maxDimensionPixels: CGFloat = 1024.0
    private static let jpegQuality: CGFloat = 0.88
    private static let reservedLocalIds: Set<String> = [
        LocalBrowseID.downloads,
        LocalBrowseID.all,
        LocalBrowseID.offlineBackup,
        LocalBrowseID.webDAV,
        LocalBrowseID.smb,
    ]

    /// Incremented per normalized playlist id whenever a cover is saved, decoded, or removed so
    /// SwiftUI views reading `image(for:)`, `hasCustomCover(for:)`, or `artworkURLString(for:)`
    /// refresh instantaneously on the next frame.
    private var revisions: [String: Int] = [:]
    private var existingKeys: Set<String> = []
    private var scanRevision: Int = 0
    @ObservationIgnored private var removedKeys: Set<String> = []
    @ObservationIgnored private var decodingKeys: Set<String> = []
    @ObservationIgnored private let memoryCache = NSCache<NSString, UIImage>()
    @ObservationIgnored private let directory: URL

    init() {
        let baseDir: URL = URL.applicationSupportDirectory
        let dir = baseDir.appending(path: Self.folderName, directoryHint: .isDirectory)
        self.directory = dir
        self.memoryCache.countLimit = 48
        Task.detached(priority: .utility) { [weak self] in
            let found = Self.scanCoverKeysOffMain(in: dir)
            await MainActor.run {
                guard let self else { return }
                let merged = found.subtracting(self.removedKeys)
                if !merged.isSubset(of: self.existingKeys) {
                    self.existingKeys.formUnion(merged)
                    self.scanRevision += 1
                }
            }
        }
    }

    nonisolated static func canCustomize(browseId: String) -> Bool {
        let trimmed: String = browseId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !reservedLocalIds.contains(trimmed) else { return false }
        return BrowseType.of(browseId: trimmed) == .playlist
    }

    nonisolated static func normalizedId(_ rawId: String) -> String {
        var value: String = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix(LocalBrowseID.playlistPrefix) {
            value = String(value.dropFirst(LocalBrowseID.playlistPrefix.count))
        }
        if value.hasPrefix("VL"), value.count > 2 {
            value = String(value.dropFirst(2))
        }
        guard !value.isEmpty else { return "" }
        var safe = ""
        safe.reserveCapacity(value.count)
        for ch in value {
            if ch == "/" || ch == "\\" || ch == ":" || ch == "?" || ch == "#" || ch == "*" || ch == "\"" || ch == "<" || ch == ">" || ch == "|" {
                safe.append("_")
            } else {
                safe.append(ch)
            }
        }
        if safe == "." || safe == ".." { return "" }
        return safe
    }

    private func fileURL(forNormalizedKey key: String) -> URL {
        directory.appending(path: "\(key).jpg", directoryHint: .notDirectory)
    }

    private nonisolated static func scanCoverKeysOffMain(in directory: URL) -> Set<String> {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var found: Set<String> = []
        for entry in entries {
            if entry.pathExtension.lowercased() == "jpg" {
                let stem: String = entry.deletingPathExtension().lastPathComponent
                if !stem.isEmpty { found.insert(stem) }
            }
        }
        return found
    }

    func hasCustomCover(for playlistId: String?) -> Bool {
        guard let playlistId else { return false }
        let key: String = Self.normalizedId(playlistId)
        guard !key.isEmpty else { return false }
        _ = scanRevision
        _ = revisions[key]
        return existingKeys.contains(key)
    }

    func revision(for playlistId: String?) -> Int {
        guard let playlistId else { return 0 }
        let key: String = Self.normalizedId(playlistId)
        guard !key.isEmpty else { return 0 }
        _ = scanRevision
        return revisions[key] ?? 0
    }

    /// Returns a file URL string (with a fragment revision tag so `ArtworkPaletteCache` and
    /// `ArtworkImageCache` never serve a stale entry after replacement) when a custom cover exists.
    func artworkURLString(for playlistId: String?) -> String? {
        guard let playlistId else { return nil }
        let key: String = Self.normalizedId(playlistId)
        guard !key.isEmpty else { return nil }
        _ = scanRevision
        let rev: Int = revisions[key] ?? 0
        guard existingKeys.contains(key) else { return nil }
        let url: URL = fileURL(forNormalizedKey: key)
        return rev > 0 ? "\(url.absoluteString)#v=\(rev)" : url.absoluteString
    }

    /// Memory-only lookup on MainActor: on a miss, kicks off off-main disk read + JPEG decode and
    /// bumps `revisions[key]` once ready so SwiftUI refreshes without blocking scrolling.
    func image(for playlistId: String?) -> UIImage? {
        guard let playlistId else { return nil }
        let key: String = Self.normalizedId(playlistId)
        guard !key.isEmpty else { return nil }
        _ = scanRevision
        _ = revisions[key]
        guard existingKeys.contains(key) else { return nil }
        let nsKey = key as NSString
        if let cached = memoryCache.object(forKey: nsKey) {
            return cached
        }
        guard !decodingKeys.contains(key) else { return nil }
        decodingKeys.insert(key)
        let url: URL = fileURL(forNormalizedKey: key)
        Task.detached(priority: .userInitiated) { [weak self] in
            let decoded: UIImage? = {
                guard let data = try? Data(contentsOf: url),
                      let image = UIImage(data: data) else { return nil }
                return image.preparingForDisplay() ?? image
            }()
            await MainActor.run {
                guard let self else { return }
                self.decodingKeys.remove(key)
                guard let decoded, self.existingKeys.contains(key), !self.removedKeys.contains(key) else { return }
                self.memoryCache.setObject(decoded, forKey: key as NSString)
                self.revisions[key] = (self.revisions[key] ?? 0) + 1
            }
        }
        return nil
    }

    @discardableResult
    func saveCover(data: Data, for playlistId: String) async -> Bool {
        let key: String = Self.normalizedId(playlistId)
        guard !key.isEmpty else { return false }
        let targetDir: URL = directory
        let targetURL: URL = fileURL(forNormalizedKey: key)
        let processed: (Data, UIImage)? = await Task.detached(priority: .userInitiated) {
            guard let (jpeg, rendered) = Self.cropAndEncodeSquareJPEG(from: data) else { return nil }
            do {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                try jpeg.write(to: targetURL, options: [.atomic])
                return (jpeg, rendered)
            } catch {
                return nil
            }
        }.value
        guard let (_, rendered) = processed else { return false }
        removedKeys.remove(key)
        decodingKeys.remove(key)
        memoryCache.setObject(rendered, forKey: key as NSString)
        existingKeys.insert(key)
        revisions[key] = (revisions[key] ?? 0) + 1
        return true
    }

    func removeCover(for playlistId: String) {
        let key: String = Self.normalizedId(playlistId)
        guard !key.isEmpty else { return }
        let targetURL: URL = fileURL(forNormalizedKey: key)
        removedKeys.insert(key)
        decodingKeys.remove(key)
        memoryCache.removeObject(forKey: key as NSString)
        existingKeys.remove(key)
        revisions[key] = (revisions[key] ?? 0) + 1
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: targetURL)
        }
    }

    nonisolated private static func cropAndEncodeSquareJPEG(from data: Data) -> (Data, UIImage)? {
        guard let source = UIImage(data: data) else { return nil }
        let srcSize: CGSize = source.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }
        let minEdge: CGFloat = min(srcSize.width, srcSize.height)
        let pixelScale: CGFloat = max(source.scale, 1.0)
        let targetSide: CGFloat = max(1.0, min(minEdge * pixelScale, maxDimensionPixels).rounded())
        let scaleFactor: CGFloat = targetSide / minEdge
        let drawWidth: CGFloat = srcSize.width * scaleFactor
        let drawHeight: CGFloat = srcSize.height * scaleFactor
        let drawX: CGFloat = (targetSide - drawWidth) * 0.5
        let drawY: CGFloat = (targetSide - drawHeight) * 0.5

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetSide, height: targetSide), format: format)
        let cropped: UIImage = renderer.image { _ in
            source.draw(in: CGRect(x: drawX, y: drawY, width: drawWidth, height: drawHeight))
        }
        guard let jpeg = cropped.jpegData(compressionQuality: jpegQuality) else { return nil }
        return (jpeg, cropped)
    }
}

/// Renders a playlist's custom local cover when present, otherwise falls back to ``ArtworkImage``.
struct PlaylistCoverImage: View {
    let playlistId: String?
    let fallback: String?
    let pixels: Int
    var cornerRadius: CGFloat = AppTheme.artCorner
    var placeholderSymbol: String = AppSymbol.musicNote
    var contentMode: ContentMode = .fill

    private var store: CustomPlaylistCoverStore { CustomPlaylistCoverStore.shared }

    var body: some View {
        let custom: UIImage? = store.image(for: playlistId)
        if let custom {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            Rectangle()
                .fill(Color(.secondarySystemFill))
                .overlay {
                    Image(uiImage: custom)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        } else {
            ArtworkImage(fallback, pixels: pixels, cornerRadius: cornerRadius,
                         placeholderSymbol: placeholderSymbol, contentMode: contentMode)
        }
    }
}

/// Shared confirmation dialog + `PhotosPicker` modifier for choosing or removing a playlist's
/// custom cover image.
struct PlaylistCoverPickerModifier: ViewModifier {
    let playlistId: String
    @Binding var isPresented: Bool
    var onSaved: (() -> Void)?
    var onRemoved: (() -> Void)?

    @State private var showingPhotosPicker = false
    @State private var selectedItem: PhotosPickerItem?

    private var coverStore: CustomPlaylistCoverStore { CustomPlaylistCoverStore.shared }
    private var isTC: Bool { LanguageBundle.isTraditionalChinese }

    func body(content: Content) -> some View {
        let hasCover: Bool = coverStore.hasCustomCover(for: playlistId)
        content
            .confirmationDialog(
                isTC ? "變更封面圖片" : "Change cover image",
                isPresented: $isPresented,
                titleVisibility: .visible
            ) {
                Button(isTC ? "從照片圖庫選擇" : "Choose from Photo Library") {
                    // Yield briefly so the confirmation dialog finishes dismissing before
                    // presenting the system PhotosPicker sheet on iOS 17+.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        showingPhotosPicker = true
                    }
                }
                if hasCover {
                    Button(isTC ? "移除目前自訂封面" : "Remove custom cover", role: .destructive) {
                        Haptics.shared.play(.select)
                        coverStore.removeCover(for: playlistId)
                        onRemoved?()
                    }
                }
                Button(L10n.cancel, role: .cancel) {}
            }
            .photosPicker(
                isPresented: $showingPhotosPicker,
                selection: $selectedItem,
                matching: .images
            )
            .onChange(of: selectedItem) { _, newItem in
                guard let newItem else { return }
                let targetId: String = playlistId
                Task { @MainActor in
                    let loadedData: Data? = try? await newItem.loadTransferable(type: Data.self)
                    selectedItem = nil
                    guard let loadedData else { return }
                    let saved: Bool = await coverStore.saveCover(data: loadedData, for: targetId)
                    if saved {
                        Haptics.shared.play(.select)
                        onSaved?()
                    }
                }
            }
    }
}

extension View {
    func playlistCoverPicker(
        playlistId: String,
        isPresented: Binding<Bool>,
        onSaved: (() -> Void)? = nil,
        onRemoved: (() -> Void)? = nil
    ) -> some View {
        modifier(PlaylistCoverPickerModifier(
            playlistId: playlistId,
            isPresented: isPresented,
            onSaved: onSaved,
            onRemoved: onRemoved
        ))
    }
}
