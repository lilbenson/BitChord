import BitChordCore
import Canvas
import MediaPlayer
import Observation
import PlaybackQueue
import SwiftUI
import Theming

// Ports PlayerState.kt's PlayerArtwork (one cover for every surface, whether it has loaded, and
// the bounded retries after a failure) and the artwork halves of NowPlayingScreen.kt: the sleeve,
// the full-bleed banner it dissolves into, and the stats for nerds on its foot.

// MARK: - The cover

/// The player's cover: loaded once at the player's size and shared by the sleeve, the banner, the
/// thumbnail over a panel and the landscape sleeve, so none of them reloads it.
///
/// A cover that fails gets a few more goes, spaced out: the usual reason is no network at all,
/// and past a few tries the placeholder tile is the honest thing to draw.
@MainActor
@Observable
final class PlayerArtworkLoader {
    nonisolated static let retries = 3
    nonisolated static let retryDelay: TimeInterval = 1.5

    private(set) var url: URL?
    private(set) var image: UIImage?
    /// In-memory stand-in cover decoded once for the active song so both the lyrics-mode small
    /// thumbnail and the main-mode large cover share one pre-decoded `UIImage` with zero
    /// synchronous disk I/O during Cover ↔ Lyrics transitions.
    @ObservationIgnored private var cachedStandInKey: String?
    @ObservationIgnored private var cachedStandInImage: UIImage?
    /// Which go at this cover we are on.
    private(set) var attempt = 0

    var loaded: Bool { image != nil }

    /// Returns the shared pre-decoded cover image for `song`: the high-res player image once
    /// loaded (strictly matching `song`'s own cover URL, never a stale prior track), or the cached
    /// in-memory row/MiniPlayer thumbnail stand-in without blocking the Main Thread.
    func sharedImage(for song: Song?) -> UIImage? {
        let targetURL = Self.url(for: song)
        if let image, targetURL == self.url { return image }
        let key = targetURL?.absoluteString ?? song?.thumbnailUrl ?? song?.officialYouTubeFallbackVideoId
        if key == cachedStandInKey, let cachedStandInImage {
            return cachedStandInImage
        }
        guard let song else { return nil }
        let fallbackId = song.officialYouTubeFallbackVideoId
        // 1. Check unsized high-res cache (primary URL + same-videoId YouTube fallbacks).
        if let targetURL {
            for candidate in [targetURL] + Artwork.youtubeFallbackURLs(for: targetURL) {
                if let mem = ArtworkImageCache.shared.memoryImage(for: candidate) {
                    cachedStandInKey = key
                    cachedStandInImage = mem
                    return mem
                }
            }
        }
        // 2. Memory-only lookup of the list/MiniPlayer row thumbnail (plus same-videoId fallbacks)
        //    so frame 0 ALWAYS displays the exact same cover tapped in the list with zero disk I/O.
        let rowURLs: [URL] = [
            Artwork.uncropped(song.thumbnailUrl, maxPixels: ArtworkSize.row, fallbackVideoId: fallbackId).flatMap(URL.init(string:)),
            Artwork.resized(song.thumbnailUrl, to: ArtworkSize.row, fallbackVideoId: fallbackId).flatMap(URL.init(string:)),
        ].compactMap { $0 }
        for baseURL in rowURLs {
            for candidate in [baseURL] + Artwork.youtubeFallbackURLs(for: baseURL) {
                if let mem = ArtworkImageCache.shared.memoryImage(for: candidate, pixels: ArtworkSize.row) {
                    cachedStandInKey = key
                    cachedStandInImage = mem
                    return mem
                }
            }
        }
        return nil
    }

    typealias Fetch = @Sendable (URL) async -> UIImage?

    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let retryDelay: TimeInterval

    init(retryDelay: TimeInterval = PlayerArtworkLoader.retryDelay, fetch: @escaping Fetch = { await ArtworkImageCache.shared.image(for: $0) }) {
        self.retryDelay = retryDelay
        self.fetch = fetch
    }

    /// The cover for `song` at maximum quality while preserving its natural aspect ratio (1:1 album
    /// art, genuine rectangular album designs, or the official MV custom start thumbnail
    /// `maxresdefault.jpg` with strict `sddefault.jpg` -> `hqdefault.jpg` -> `0.jpg` 404 fallback).
    static func url(for song: Song?) -> URL? {
        guard let song else { return nil }
        return highResURLString(from: song.thumbnailUrl, fallbackVideoId: song.officialYouTubeFallbackVideoId)
            .flatMap(URL.init(string:))
    }

    /// Rewrites Google / YouTube image URLs to their highest-resolution uncropped official cover:
    /// - `googleusercontent.com` / `ggpht.com`: `=s1600-l95-rj` (long edge 1600 px, native ratio)
    /// - `i.ytimg.com/vi/...` (or missing MV cover): official start thumbnail `maxresdefault.jpg`,
    ///   strictly filtering out YouTube random mid-video frames (`/1.jpg`–`/3.jpg`, `/hq1`–`/sd3`).
    static func highResURLString(from raw: String?, fallbackVideoId: String? = nil) -> String? {
        Artwork.uncropped(raw, maxPixels: 1600, fallbackVideoId: fallbackVideoId)
    }

    /// Official start-thumbnail fallback ladder (`sddefault.jpg` -> `hqdefault.jpg` -> `0.jpg`)
    /// when `maxresdefault.jpg` returns HTTP 404.
    private static func fallbackURLs(for url: URL) -> [URL] {
        Artwork.youtubeFallbackURLs(for: url)
    }

    /// Deterministic frame-0 check for whether `song` uses a 16:9 widescreen MV cover versus a
    /// standard 1:1 official album cover — delegates to ``Song/isWidescreenMVCover`` so SongRow,
    /// MiniPlayer, Lyrics thumb, PortraitPlayer, and LandscapePlayer agree 100% on every frame.
    static func isWidescreenMVCover(song: Song?, urlString: String? = nil, image: UIImage? = nil) -> Bool {
        if let song {
            if song.isWidescreenMVCover { return true }
            if Artwork.hasSquareGoogleHint(song.thumbnailUrl) { return false }
        }
        if Artwork.isYouTubeVideoThumbnail(urlString) || Artwork.hasWidescreenGoogleHint(urlString) {
            return true
        }
        if song?.albumId == nil, let image, image.size.width > 0, image.size.height > 0 {
            return (image.size.width / image.size.height) > 1.22
        }
        return false
    }

    /// Sizes the main Now Playing artwork container so rounded corners and drop shadow hug the
    /// ACTUAL rendered image bounds (eliminating any 1:1 gray ghost frame behind portrait covers):
    /// - **16:9 MV cover** (`isWidescreenMVCover`): locks immediately on frame 0 to exact `16:9`
    ///   aligned with the controls width (`width = maxWidth, height = width * 9 / 16`).
    /// - **Standard 1:1 album cover** (`image == nil` or natural ratio within `0.90...1.12`):
    ///   preserves the exact untouched full-width 1:1 large square container (`side = min(w, h)`).
    /// - **Portrait / non-square official album cover** (e.g. Jay Chou vertical albums): fits the
    ///   exact natural aspect ratio inside `(w, h)` so `.docked` clips and shadows tightly around
    ///   the portrait edges with zero 1:1 side ghosting.
    static func fittedSize(
        for image: UIImage?,
        maxWidth: CGFloat,
        maxHeight: CGFloat,
        minSide: CGFloat,
        urlString: String? = nil,
        song: Song? = nil
    ) -> CGSize {
        let w = max(maxWidth, minSide)
        let h = max(maxHeight, minSide)
        if isWidescreenMVCover(song: song, urlString: urlString, image: image) {
            let ratio: CGFloat = 16.0 / 9.0
            if ratio >= w / h {
                return CGSize(width: w, height: max(w / ratio, minSide))
            } else {
                return CGSize(width: max(h * ratio, minSide), height: h)
            }
        }
        if let image, image.size.width > 0, image.size.height > 0 {
            let natural = image.size.width / image.size.height
            if natural < 0.90 || natural > 1.12 {
                let clamped = min(max(natural, 0.56), 1.80)
                if clamped >= w / h {
                    return CGSize(width: w, height: max(w / clamped, minSide))
                } else {
                    return CGSize(width: max(h * clamped, minSide), height: h)
                }
            }
        }
        // Standard 1:1 official album artwork: exact untouched full-width square.
        let side = min(w, h)
        return CGSize(width: side, height: side)
    }

    /// The mini player's cover: what the first frames of a flight show while the player's own
    /// 1200 px cover is still loading, instead of the placeholder tile over a cover the mini player
    /// is plainly showing. From memory, else decoded from its file now: the memory cache is purged
    /// behind the mini player's back (a stay in the background does it) while the bar keeps
    /// drawing its copy, and a flight that waited for a task started with the tile.
    static func standIn(for song: Song?) -> UIImage? {
        guard let url = Artwork.resized(song?.thumbnailUrl, to: ArtworkSize.row).flatMap(URL.init(string:)) else { return nil }
        let cache = ArtworkImageCache.shared
        return cache.memoryImage(for: url, pixels: ArtworkSize.row) ?? cache.diskImage(for: url, pixels: ArtworkSize.row)
    }

    /// Loads `url`, retrying a failure up to ``retries`` times. Call from `.task(id: url)`.
    func load(_ url: URL?) async {
        if url != self.url {
            self.url = url
            attempt = 0
            // Two tracks off one album share a cover URL (`url == self.url`): kept untouched.
            // When moving to a track with a different cover URL, drop the prior track's bitmap
            // immediately so `sharedImage(for:)` displays the new track's own cached thumbnail on
            // frame 0 instead of flashing the previous song's cover.
            image = nil
            cachedStandInKey = nil
            cachedStandInImage = nil
        }
        guard let url else { return }
        if let cached = ArtworkImageCache.shared.memoryImage(for: url) {
            image = cached
            return
        }
        let fallbacks = Self.fallbackURLs(for: url)
        while !Task.isCancelled {
            if let fetched = await fetch(url) {
                guard url == self.url else { return }
                image = fetched
                return
            }
            for fallback in fallbacks {
                if let fetched = await fetch(fallback) {
                    guard url == self.url else { return }
                    image = fetched
                    return
                }
            }
            guard url == self.url, attempt < Self.retries else {
                if url == self.url { image = nil }
                return
            }
            attempt += 1
            try? await Task.sleep(for: .seconds(retryDelay))
        }
    }
}

// MARK: - Warming

/// Warms the covers a skip is about to show: the next and previous queue entries' player cover,
/// mesh, tint and blurred backdrop, so the swap paints them on its first frame. Everything is read
/// at the URL and size the player itself asks for, and the colour reads take the cover's bytes from
/// the image cache, so each neighbour costs one download and nothing is fetched twice.
///
/// Like the list prefetch it has no data-saver gate: the app has no such setting to read.
@MainActor
final class PlayerArtworkWarmer {
    /// Skipping through several tracks in a row warms only where it comes to rest.
    static let settleDelay: Duration = .seconds(1.5)

    private let images: ArtworkImageCache
    private let palettes: ArtworkPaletteCache
    private let delay: Duration
    private var pending: Task<Void, Never>?

    init(images: ArtworkImageCache = .shared, palettes: ArtworkPaletteCache = .shared, delay: Duration = PlayerArtworkWarmer.settleDelay) {
        self.images = images
        self.palettes = palettes
        self.delay = delay
    }

    /// The entries a skip back or forward lands on.
    static func neighbours(in state: PlaybackQueueState) -> [Song] {
        [state.previousIndex, state.nextIndex].compactMap { $0.flatMap { state.songs.indices.contains($0) ? state.songs[$0] : nil } }
    }

    /// Warms `songs` once the queue has stayed put for ``settleDelay``.
    func schedule(_ songs: [Song]) {
        pending?.cancel()
        pending = Task { [self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await warm(songs)
        }
    }

    func warm(_ songs: [Song]) async {
        let urls = songs.compactMap(PlayerArtworkLoader.url(for:))
        let size = ArtworkSize.player
        for url in urls {
            // Unsized, the key the player draws its cover from.
            async let cover = images.image(for: url)
            async let mesh = palettes.mesh(for: url, artPixels: size)
            async let seed = palettes.seed(for: url, artPixels: size)
            async let blur = palettes.blurredArtwork(for: url, artPixels: size)
            _ = await (cover, mesh, seed, blur)
        }
    }
}

// MARK: - Sleeve

/// The square cover card: the picture or the placeholder tile, and the clip over it. Its size,
/// corners and shadow are the dock's (`.docked`). The shadow is only cast once there is a picture:
/// on the flat placeholder tile a shadow reads as a second, darker square.
struct PlayerSleeve: View, Equatable {
    let image: UIImage?
    /// Optional source URL used to detect 4:3 letterboxed YouTube thumbnails (`i.ytimg.com/vi/`)
    /// when `preferMusicOnly` enforces a 1:1 edge-to-edge album cover crop.
    var imageURL: URL? = nil
    /// The clip, when it plays inside the sleeve rather than as the banner.
    var canvas: CanvasArtwork?
    var isPlaying = false
    var pausedForTransition = false
    /// True on the full player surface so portrait/landscape rectangular covers render cleanly
    /// inside their aspect-matched slot.
    var preserveAspectRatio = false
    /// True when the sleeve is locked to a 16:9 MV container: renders with `.fill` so 1280×720
    /// `maxresdefault.jpg` fits 100% edge-to-edge and 4:3 letterboxed `sddefault`/`hqdefault`
    /// trims ONLY baked-in top/bottom black bars with zero head cut-off or flattened ribbons.
    var isWidescreenMV = false
    var onCanvasRendered: (Bool) -> Void = { _ in }
    var onCanvasFrame: ((ArtworkPixels) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.image === rhs.image
            && lhs.imageURL == rhs.imageURL
            && lhs.canvas == rhs.canvas
            && lhs.isPlaying == rhs.isPlaying
            && lhs.pausedForTransition == rhs.pausedForTransition
            && lhs.preserveAspectRatio == rhs.preserveAspectRatio
            && lhs.isWidescreenMV == rhs.isWidescreenMV
    }

    var body: some View {
        // Only show the dark placeholder backing while `image == nil`: once the cover is loaded,
        // use `Color.clear` so no 1:1 gray ghost rectangle can ever peek out behind portrait or
        // non-square covers during layout or transitions.
        (image == nil ? Color.black.opacity(0.18) : Color.clear)
            .overlay {
                if let image {
                    // Only 4:3 letterboxed YouTube fallback frames (`sddefault`/`hqdefault`/`0.jpg`)
                    // need `.fill` inside their 16:9 slot to trim baked-in top/bottom black bars.
                    // All official 1:1, portrait, and native 16:9 covers use `.scaledToFit()` so
                    // non-1:1 artwork can NEVER be horizontally stretched during any transition.
                    let isBarred4x3 = isWidescreenMV && Artwork.isLetterboxedYouTube4x3(
                        width: Double(image.size.width),
                        height: Double(image.size.height),
                        urlString: imageURL?.absoluteString
                    )
                    if isBarred4x3 {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    }
                } else {
                    Image(systemName: AppSymbol.musicNote)
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                }
            }
            .overlay {
                if let canvas {
                    PlayerCanvasView(
                        canvas: canvas,
                        isPlaying: isPlaying,
                        pausedForTransition: pausedForTransition,
                        onRenderedChange: onCanvasRendered,
                        onFrame: onCanvasFrame
                    )
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.18), value: image == nil)
    }
}

// MARK: - Full-bleed banner

/// The artwork edge to edge, running up behind the status bar and dissolving into the backdrop
/// where the sleeve's bottom edge would have been — so the screen carries on in the colours the
/// artwork ended in. The clip, when there is one, plays here instead of in the sleeve. Its size,
/// dissolve and corners are the dock's (`.docked`).
struct PlayerHeroBanner: View {
    let image: UIImage?
    var canvas: CanvasArtwork?
    var isPlaying = false
    var pausedForTransition = false
    var onCanvasRendered: (Bool) -> Void = { _ in }
    var onCanvasFrame: ((ArtworkPixels) -> Void)?

    var body: some View {
        // Overlays of a flexible clear base, so the filled picture can't size the banner.
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
            .overlay {
                if let canvas {
                    PlayerCanvasView(
                        canvas: canvas,
                        isPlaying: isPlaying,
                        pausedForTransition: pausedForTransition,
                        onRenderedChange: onCanvasRendered,
                        onFrame: onCanvasFrame
                    )
                    .dockClipFade()
                }
            }
            .animation(.easeOut(duration: 0.3), value: image == nil)
    }
}

// MARK: - Stats for nerds

/// The measured stream on the foot of the sleeve, and under it what Automix's analysis is doing.
/// A shadow keeps the white line legible over a pale stretch of cover.
struct PlayerNerdStatsOverlay: View {
    let statsLine: String?
    let automixLine: String?
    /// The lock screen's animated-cover chain, when the player passes it.
    var lockArt: LockArtDiagnostic? = nil

    var body: some View {
        VStack(spacing: 1) {
            if let statsLine {
                Text(statsLine)
                    .foregroundStyle(.white.opacity(0.65))
                    .accessibilityIdentifier("nowPlaying.nerdStats")
            }
            if let automixLine {
                Text(automixLine).foregroundStyle(.white.opacity(0.5))
            }
        }
        .font(.caption2.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .allowsHitTesting(false)
    }

    /// Lock art: the keys the system lists for this app, our last decision, and whether the live
    /// Now Playing info holds an animated cover right now.
    static func lockArtLine(_ decision: String) -> String {
        guard #available(iOS 26.0, *) else { return "Lock art: iOS below 26 · \(decision)" }
        let names = [MPNowPlayingInfoProperty1x1AnimatedArtwork: "1x1", MPNowPlayingInfoProperty3x4AnimatedArtwork: "3x4"]
        let listed = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys.map { names[$0] ?? $0 }
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let held = names.keys.filter { info[$0] != nil }.compactMap { names[$0] }.sorted()
        let keys = listed.isEmpty ? "none" : listed.joined(separator: ",")
        let inInfo = held.isEmpty ? "no" : held.joined(separator: ",")
        return "Lock art: system keys \(keys) · \(decision) · in Now Playing: \(inInfo)"
    }
}
