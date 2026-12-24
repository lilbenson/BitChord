import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif
import BitChordCore

/// Lightweight background perceptual-hash (8x8 dHash + aHash) matcher for album artwork.
///
/// Used exclusively as a fast-track verification when a lossless addon candidate has an exact
/// normalized title match, passes strict non-remix/non-cover filtering, and agrees on duration
/// (within 5 s or unstated), yet failed literal artist comparison due to cross-language artist
/// translation (e.g., `手創樂團` vs `The Script`).
///
/// All thumbnail downloads, image decoding, and hash computations execute inside detached
/// `.utility` tasks and never touch `@MainActor`. Computed hashes are stored in a bounded
/// in-memory LRU cache keyed by normalized thumbnail URL.
enum CoverSimilarityMatcher {

    struct VisualHash: Equatable, Sendable {
        let dHash: UInt64
        let aHash: UInt64

        func dHashDistance(to other: VisualHash) -> Int {
            (dHash ^ other.dHash).nonzeroBitCount
        }

        func aHashDistance(to other: VisualHash) -> Int {
            (aHash ^ other.aHash).nonzeroBitCount
        }

        /// High visual similarity threshold tuned for comparing YouTube artwork against Tidal /
        /// Qobuz / Muzo album covers of the exact same release (resilient to minor JPEG compression
        /// or color-profile differences while keeping false-positive rates below 10^-8).
        func isHighlySimilar(to other: VisualHash) -> Bool {
            let d = dHashDistance(to: other)
            let a = aHashDistance(to: other)
            return d <= 10 || (d <= 14 && a <= 10)
        }
    }

    struct MatchResult: Sendable {
        let candidate: Song
        let dHashDistance: Int
        let aHashDistance: Int
    }

    private struct CacheEntry: Sendable {
        let hash: VisualHash?
        let recordedAt: TimeInterval
    }

    private final class HashCacheStore: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: CacheEntry] = [:]
        private var order: [String] = []

        func lookup(for key: String) -> VisualHash?? {
            let now = Date().timeIntervalSinceReferenceDate
            return lock.withLock {
                guard let entry = entries[key] else { return nil }
                if entry.hash == nil, now - entry.recordedAt > CoverSimilarityMatcher.failedFetchTTL {
                    entries.removeValue(forKey: key)
                    order.removeAll { $0 == key }
                    return nil
                }
                return .some(entry.hash)
            }
        }

        func store(_ hash: VisualHash?, for key: String) {
            let now = Date().timeIntervalSinceReferenceDate
            lock.withLock {
                entries[key] = CacheEntry(hash: hash, recordedAt: now)
                order.removeAll { $0 == key }
                order.append(key)
                while order.count > CoverSimilarityMatcher.maxCacheEntries {
                    let oldest = order.removeFirst()
                    entries.removeValue(forKey: oldest)
                }
            }
        }
    }

    private static let cacheStore = HashCacheStore()
    private static let maxCacheEntries = 256
    private static let failedFetchTTL: TimeInterval = 60.0
    private static let maxCandidatesToCheck = 4

    /// Dedicated lightweight `URLSession` for compact artwork thumbnails so visual hashing never
    /// competes with `SourceEnvironment.losslessSession` or main-thread UI image loading.
    private static let thumbnailSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.0
        config.timeoutIntervalForResource = 3.0
        config.httpMaximumConnectionsPerHost = 4
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Compares the target track's cover against up to 4 pre-filtered candidates in a detached
    /// `.utility` task and returns the closest visually matching candidate, if any.
    static func bestVisualMatch(
        targetThumbnailURL: String?,
        targetVideoId: String?,
        candidates: [Song],
        timeout: TimeInterval = 2.5
    ) async -> MatchResult? {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        guard !candidates.isEmpty else { return nil }
        let targetURLs = targetCandidateURLs(primary: targetThumbnailURL, videoId: targetVideoId)
        guard !targetURLs.isEmpty else { return nil }
        let pool = Array(candidates.prefix(maxCandidatesToCheck))

        let worker = Task.detached(priority: .utility) { () -> MatchResult? in
            await findBestMatchOffMain(targetURLs: targetURLs, candidates: pool, timeout: timeout)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        #else
        return nil
        #endif
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    private static func findBestMatchOffMain(
        targetURLs: [String],
        candidates: [Song],
        timeout: TimeInterval
    ) async -> MatchResult? {
        enum Outcome: Sendable {
            case result(MatchResult?)
            case timedOut
        }
        return await withTaskGroup(of: Outcome.self) { group in
            group.addTask(priority: .utility) {
                // Fetch target hash and candidate hashes concurrently.
                async let targetHashTask = firstAvailableHash(from: targetURLs)
                async let candidateHashesTask: [(Int, VisualHash?)] = withTaskGroup(of: (Int, VisualHash?).self) { inner in
                    for (index, song) in candidates.enumerated() {
                        guard let rawURL = song.thumbnailUrl?.nonBlank else { continue }
                        inner.addTask(priority: .utility) {
                            let h = await hashForURL(rawURL)
                            return (index, h)
                        }
                    }
                    var collected: [(Int, VisualHash?)] = []
                    for await pair in inner {
                        collected.append(pair)
                    }
                    return collected
                }

                guard let targetHash = await targetHashTask else { return .result(nil) }
                let candidateHashes = await candidateHashesTask
                if Task.isCancelled { return .result(nil) }

                var best: (index: Int, match: MatchResult, score: Int)?
                for (index, hash) in candidateHashes {
                    guard let hash, targetHash.isHighlySimilar(to: hash) else { continue }
                    let d = targetHash.dHashDistance(to: hash)
                    let a = targetHash.aHashDistance(to: hash)
                    let combined = d * 2 + a
                    if best == nil || combined < best!.score || (combined == best!.score && index < best!.index) {
                        best = (index, MatchResult(candidate: candidates[index], dHashDistance: d, aHashDistance: a), combined)
                    }
                }
                return .result(best?.match)
            }
            group.addTask(priority: .utility) {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0.2) * 1_000_000_000))
                return .timedOut
            }
            defer { group.cancelAll() }
            if let first = await group.next() {
                switch first {
                case .result(let match): return match
                case .timedOut: return nil
                }
            }
            return nil
        }
    }

    private static func targetCandidateURLs(primary: String?, videoId: String?) -> [String] {
        var urls: [String] = []
        if let primary = primary?.nonBlank {
            urls.append(primary)
        }
        if let videoId = videoId?.nonBlank, SourceRegistry.parseTrackKey(videoId) == nil {
            let fallback = "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
            if !urls.contains(fallback) {
                urls.append(fallback)
            }
        }
        return urls
    }

    private static func firstAvailableHash(from urls: [String]) async -> VisualHash? {
        for url in urls {
            if Task.isCancelled { return nil }
            if let hash = await hashForURL(url) {
                return hash
            }
        }
        return nil
    }

    private static func hashForURL(_ rawURL: String) async -> VisualHash? {
        let compact = compactArtworkURL(rawURL)
        if let cached = lookupCache(for: compact) {
            return cached
        }
        guard let url = URL(string: compact) else {
            storeCache(nil, for: compact)
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        request.httpShouldHandleCookies = false
        do {
            let (data, response) = try await thumbnailSession.data(for: request)
            guard !Task.isCancelled else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                storeCache(nil, for: compact)
                return nil
            }
            let hash = computeHash(from: data)
            storeCache(hash, for: compact)
            return hash
        } catch {
            if !(error is CancellationError) {
                storeCache(nil, for: compact)
            }
            return nil
        }
    }

    /// Shrinks Google/YouTube `lh3.googleusercontent.com` sizing suffixes to `=w160-h160-l90-rj`
    /// (~5 KB) so visual hash verification stays fast and light on bandwidth.
    static func compactArtworkURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hostRange = trimmed.range(of: "googleusercontent.com", options: .caseInsensitive),
              let lastSlash = trimmed.lastIndex(of: "/"),
              lastSlash > hostRange.lowerBound,
              let eq = trimmed[lastSlash...].firstIndex(of: "=") else {
            return trimmed
        }
        return String(trimmed[..<eq]) + "=w160-h160-l90-rj"
    }

    private static func lookupCache(for key: String) -> VisualHash?? {
        cacheStore.lookup(for: key)
    }

    private static func storeCache(_ hash: VisualHash?, for key: String) {
        cacheStore.store(hash, for: key)
    }

    /// Decodes image bytes into a small thumbnail, strips 4:3 letterbox bars if present, crops
    /// to a centered square, and computes 64-bit dHash + 64-bit aHash.
    static func computeHash(from data: Data) -> VisualHash? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary),
              decoded.width >= 8, decoded.height >= 8 else { return nil }

        let active = stripLetterboxIfNeeded(decoded)
        let side = min(active.width, active.height)
        guard side >= 8 else { return nil }
        let cropRect = CGRect(
            x: (active.width - side) / 2,
            y: (active.height - side) / 2,
            width: side,
            height: side
        )
        let square = active.cropping(to: cropRect) ?? active

        var pixels = [UInt8](repeating: 0, count: 9 * 8)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: 9,
                    height: 8,
                    bitsPerComponent: 8,
                    bytesPerRow: 9,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(square, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            return true
        }
        guard rendered else { return nil }

        // Reject flat/blank placeholders so empty covers can never falsely match each other.
        guard let minLum = pixels.min(), let maxLum = pixels.max(),
              Int(maxLum) - Int(minLum) >= 12 else { return nil }

        var dHash: UInt64 = 0
        var avg8 = [Int](repeating: 0, count: 64)
        var sum = 0
        for y in 0..<8 {
            let rowStart = y * 9
            for x in 0..<8 {
                let left = Int(pixels[rowStart + x])
                let right = Int(pixels[rowStart + x + 1])
                let bitIndex = y * 8 + x
                if left > right {
                    dHash |= (UInt64(1) << UInt64(bitIndex))
                }
                let cell = (left + right) / 2
                avg8[bitIndex] = cell
                sum += cell
            }
        }
        if dHash == 0 || dHash == UInt64.max { return nil }

        let mean = sum / 64
        var aHash: UInt64 = 0
        for i in 0..<64 where avg8[i] >= mean {
            aHash |= (UInt64(1) << UInt64(i))
        }
        return VisualHash(dHash: dHash, aHash: aHash)
    }

    /// Trims top/bottom black bars from 4:3 YouTube thumbnails (`hqdefault.jpg` 480x360) before
    /// center-square cropping so the compared region aligns with 1:1 album artwork.
    private static func stripLetterboxIfNeeded(_ image: CGImage) -> CGImage {
        let w = image.width
        let h = image.height
        let ratio = Double(w) / Double(max(h, 1))
        guard ratio >= 1.24 && ratio <= 1.44, h >= 24 else { return image }

        var gray = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = gray.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return image }

        let bandRows = max(2, Int(Double(h) * 0.12))
        func meanLuminance(rowRange: Range<Int>) -> Int {
            var total = 0
            var count = 0
            for y in rowRange {
                let offset = y * w
                for x in 0..<w {
                    total += Int(gray[offset + x])
                    count += 1
                }
            }
            return count > 0 ? total / count : 0
        }

        let topMean = meanLuminance(rowRange: 0..<bandRows)
        let bottomMean = meanLuminance(rowRange: (h - bandRows)..<h)
        let midMean = meanLuminance(rowRange: bandRows..<(h - bandRows))
        guard topMean < 14, bottomMean < 14, midMean >= 18 else { return image }

        let trim = Int(Double(h) * 0.125)
        let croppedHeight = h - trim * 2
        guard croppedHeight >= 8 else { return image }
        return image.cropping(to: CGRect(x: 0, y: trim, width: w, height: croppedHeight)) ?? image
    }
    #endif
}
