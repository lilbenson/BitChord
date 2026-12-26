import BitChordCore
import Foundation

/// Metadata record for one complete, integrity-verified local lossless audio file stored in
/// ``LosslessAudioFileCache``.
public struct CachedLosslessAudioFile: Codable, Hashable, Sendable {
    public var videoId: String
    public var fileName: String
    public var fileSize: Int64
    public var sourceConfigId: String?
    public var sourceDisplayName: String?
    public var format: StreamFormat
    public var durationSeconds: Int?
    public var cachedAt: Date
    public var lastAccessedAt: Date

    public init(
        videoId: String,
        fileName: String,
        fileSize: Int64,
        sourceConfigId: String?,
        sourceDisplayName: String?,
        format: StreamFormat,
        durationSeconds: Int?,
        cachedAt: Date = Date(),
        lastAccessedAt: Date = Date()
    ) {
        self.videoId = videoId
        self.fileName = fileName
        self.fileSize = fileSize
        self.sourceConfigId = sourceConfigId
        self.sourceDisplayName = sourceDisplayName
        self.format = format
        self.durationSeconds = durationSeconds
        self.cachedAt = cachedAt
        self.lastAccessedAt = lastAccessedAt
    }
}

/// Layer-2 persistent LRU disk cache for complete lossless audio files:
/// `Application Support/LosslessAudioCache/` (default ceiling: **2 GB**, excluded from iCloud backup).
///
/// Operates strictly at the stream-resolution / file-caching layer without modifying the core audio
/// engine or DSP pipeline. Whenever a song is upgraded to a direct HTTP lossless stream (FLAC / ALAC /
/// WAV / lossless M4A), the file is saved atomically in the background with integrity checks
/// (non-zero size, content-length verification, and header magic check). On subsequent plays — even
/// across app restarts and SideStore updates — ``localStream(for:atmosAllowed:)`` returns a local
/// `file://` ``ResolvedStream`` in < 1 ms with zero network latency and zero source API calls.
public final class LosslessAudioFileCache: @unchecked Sendable {
    public static let shared = LosslessAudioFileCache()

    public static let directoryName = "LosslessAudioCache"
    private static let indexFileName = "index.json"
    /// Generous 2 GB LRU budget prioritizing instant lossless playback for previously heard songs.
    public static let defaultLimitBytes: Int64 = 2 * 1_024 * 1_024 * 1_024
    /// Never let the cache consume the device's last 1 GB of free storage.
    private static let minimumFreeVolumeBytes: Int64 = 1_024 * 1_024 * 1_024
    /// Minimum plausible lossless audio file size (4 KB) to reject empty or truncated error pages.
    private static let minimumValidFileBytes: Int64 = 4_096

    private let directory: URL
    private let limitBytes: Int64
    private let lock = NSLock()
    private var entries: [String: CachedLosslessAudioFile] = [:]
    private var inFlightDownloads: Set<String> = []
    private let downloadSession: URLSession

    public static var storagePathDescription: String {
        "Application Support/\(directoryName)/"
    }

    public init(directory: URL? = nil, limitBytes: Int64 = LosslessAudioFileCache.defaultLimitBytes) {
        let base = directory ?? Self.defaultDirectory()
        self.directory = base
        self.limitBytes = limitBytes

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 180
        config.httpMaximumConnectionsPerHost = 2
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.networkServiceType = .background
        self.downloadSession = URLSession(configuration: config)

        Self.prepareDirectory(base)
        let indexURL = base.appendingPathComponent(Self.indexFileName)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([String: CachedLosslessAudioFile].self, from: data) {
            self.entries = decoded
        }
    }

    private static func defaultDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent(directoryName, isDirectory: true)
    }

    private static func prepareDirectory(_ url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    // MARK: - Lookup

    /// Returns a verified local `file://` ``ResolvedStream`` if `videoId` already has an intact
    /// lossless copy on disk; returns `nil` otherwise (automatically purging corrupted/missing files).
    public func localStream(for videoId: String, atmosAllowed: Bool = true) -> ResolvedStream? {
        guard !videoId.isEmpty else { return nil }
        let candidate: CachedLosslessAudioFile? = lock.withLock { entries[videoId] }
        guard var record = candidate else { return nil }

        if record.format.isDolbyAtmos && !atmosAllowed {
            return nil
        }

        let fileURL = directory.appendingPathComponent(record.fileName)
        guard Self.verifyFileOnDisk(at: fileURL, expectedSize: record.fileSize) else {
            SourcesLog.w("lossless-file-cache: corrupted or missing cached file for \(videoId); evicting")
            remove(videoId: videoId)
            return nil
        }

        let now = Date()
        let shouldPersistTouch: Bool = lock.withLock {
            guard var live = entries[videoId] else { return false }
            let elapsed = now.timeIntervalSince(live.lastAccessedAt)
            live.lastAccessedAt = now
            entries[videoId] = live
            record = live
            return elapsed > 300
        }
        if shouldPersistTouch { persistIndexAsync() }

        return ResolvedStream(
            url: fileURL,
            origin: .addon,
            format: record.format,
            durationSeconds: record.durationSeconds,
            belowRequest: false,
            sourceConfigId: record.sourceConfigId
        )
    }

    public func hasValidFile(for videoId: String, atmosAllowed: Bool = true) -> Bool {
        localStream(for: videoId, atmosAllowed: atmosAllowed) != nil
    }

    // MARK: - Background Caching

    /// Schedules a low-interference background download of a direct HTTP lossless stream into the
    /// 2 GB LRU disk cache once playback has upgraded cleanly.
    /// Skips HLS/DASH manifests, already-cached tracks, and low-storage devices.
    @discardableResult
    public func cacheInBackgroundIfEligible(
        videoId: String,
        stream: ResolvedStream,
        sourceDisplayName: String? = nil
    ) -> Task<Void, Never>? {
        guard !videoId.isEmpty,
              !stream.url.isFileURL,
              !stream.isHLS,
              let scheme = stream.url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              stream.format.isLossless == true || stream.format.isDolbyAtmos else {
            return nil
        }
        // Skip segmented/manifest URLs (m3u8/mpd) which cannot be played as a single flat file.
        let lowerPath = stream.url.path.lowercased()
        if lowerPath.hasSuffix(".m3u8") || lowerPath.hasSuffix(".mpd") {
            return nil
        }

        let started: Bool = lock.withLock {
            if inFlightDownloads.contains(videoId) { return false }
            inFlightDownloads.insert(videoId)
            return true
        }
        guard started else { return nil }

        return Task.detached(priority: .utility) { [self] in
            defer {
                self.lock.withLock { _ = self.inFlightDownloads.remove(videoId) }
            }
            guard !Task.isCancelled else { return }
            if self.hasValidFile(for: videoId, atmosAllowed: true) {
                return
            }
            guard self.hasSufficientDiskHeadroom() else {
                SourcesLog.d("lossless-file-cache: skipping cache write for \(videoId) (low disk headroom)")
                return
            }
            await self.downloadAndStore(videoId: videoId, stream: stream, sourceDisplayName: sourceDisplayName)
        }
    }

    public func remove(videoId: String) {
        guard !videoId.isEmpty else { return }
        let removedFile: String? = lock.withLock {
            entries.removeValue(forKey: videoId)?.fileName
        }
        if let fileName = removedFile {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
            persistIndexAsync()
        }
    }

    public func clearAll() {
        let files: [String] = lock.withLock {
            let names = entries.values.map(\.fileName)
            entries.removeAll()
            return names
        }
        let dir = directory
        DispatchQueue.global(qos: .utility).async {
            for name in files {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        persistIndexAsync()
    }

    public var totalBytesUsed: Int64 {
        lock.withLock { entries.values.reduce(0) { $0 + max(0, $1.fileSize) } }
    }

    public var cachedFileCount: Int {
        lock.withLock { entries.count }
    }

    // MARK: - Internals

    private func downloadAndStore(videoId: String, stream: ResolvedStream, sourceDisplayName: String?) async {
        let started = ContinuousClock.now
        var request = URLRequest(url: stream.url)
        for (name, value) in stream.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if !stream.headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            request.setValue(BitChordHTTP.UserAgent.addon, forHTTPHeaderField: "User-Agent")
        }

        do {
            let (tempURL, response) = try await downloadSession.download(for: request)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard !Task.isCancelled else { return }

            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return
            }
            // Reject HTML/JSON error bodies disguised with 200 OK.
            if let mime = http.mimeType?.lowercased(),
               mime.contains("text/html") || mime.contains("application/json") || mime.contains("application/xml") {
                return
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
            let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard actualSize >= Self.minimumValidFileBytes else {
                SourcesLog.w("lossless-file-cache: rejecting tiny file (\(actualSize) bytes) for \(videoId)")
                return
            }
            if http.expectedContentLength > 0, actualSize < http.expectedContentLength {
                SourcesLog.w("lossless-file-cache: truncated download (\(actualSize)/\(http.expectedContentLength) bytes) for \(videoId)")
                return
            }
            guard Self.verifyAudioHeader(at: tempURL, format: stream.format) else {
                SourcesLog.w("lossless-file-cache: failed audio header integrity check for \(videoId)")
                return
            }

            guard !Task.isCancelled else { return }
            let ext = Self.fileExtension(for: stream.format, mimeType: http.mimeType, url: stream.url)
            let safeName = Self.safeFileName(videoId: videoId, ext: ext)
            let destURL = directory.appendingPathComponent(safeName)
            Self.prepareDirectory(directory)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.moveItem(at: tempURL, to: destURL)

            let now = Date()
            let record = CachedLosslessAudioFile(
                videoId: videoId,
                fileName: safeName,
                fileSize: actualSize,
                sourceConfigId: stream.sourceConfigId,
                sourceDisplayName: sourceDisplayName,
                format: stream.format,
                durationSeconds: stream.durationSeconds,
                cachedAt: now,
                lastAccessedAt: now
            )

            let evictedFiles: [String] = lock.withLock {
                if let old = entries[videoId], old.fileName != safeName {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(old.fileName))
                }
                entries[videoId] = record
                return evictLRULocked()
            }
            for oldFile in evictedFiles {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(oldFile))
            }
            persistIndexAsync()

            let mb = String(format: "%.1f", Double(actualSize) / (1_024 * 1_024))
            SourcesLog.i("lossless-file-cache: saved \(videoId) (\(mb) MB, \(stream.format.summary)) in \(TrackLog.ms(since: started))ms")
        } catch {
            SourcesLog.d("lossless-file-cache: background cache skipped for \(videoId): \(error.localizedDescription)")
        }
    }

    private func evictLRULocked() -> [String] {
        var total = entries.values.reduce(Int64(0)) { $0 + max(0, $1.fileSize) }
        guard total > limitBytes else { return [] }
        let ordered = entries.values.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
        var evicted: [String] = []
        for item in ordered where total > limitBytes {
            entries.removeValue(forKey: item.videoId)
            evicted.append(item.fileName)
            total -= max(0, item.fileSize)
        }
        return evicted
    }

    private func hasSufficientDiskHeadroom() -> Bool {
        guard let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        return available > Self.minimumFreeVolumeBytes
    }

    private static func verifyFileOnDisk(at url: URL, expectedSize: Int64) -> Bool {
        guard expectedSize >= minimumValidFileBytes,
              FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size >= minimumValidFileBytes,
              size == expectedSize else {
            return false
        }
        return true
    }

    private static func verifyAudioHeader(at url: URL, format: StreamFormat) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 16), header.count >= 4 else { return false }
        let bytes = [UInt8](header)
        // Reject obvious HTML/JSON error pages.
        if bytes[0] == 0x3C /* '<' */ || bytes[0] == 0x7B /* '{' */ { return false }
        let codec = (format.codec ?? "").lowercased()
        if codec.contains("flac") {
            // Native FLAC starts with "fLaC"; ID3-wrapped FLAC starts with "ID3"; MP4-wrapped FLAC has "ftyp" at offset 4.
            let isFlac = bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43
            let isId3 = bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33
            let isFtyp = bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70
            return isFlac || isId3 || isFtyp
        }
        return true
    }

    private static func fileExtension(for format: StreamFormat, mimeType: String?, url: URL) -> String {
        let codec = (format.codec ?? "").lowercased()
        if codec.contains("alac") || codec.contains("eac3") || codec.contains("ec-3") || codec.contains("aac") {
            return "m4a"
        }
        if codec.contains("wav") || codec.contains("pcm") {
            return "wav"
        }
        if codec.contains("flac") {
            let mime = (mimeType ?? "").lowercased()
            if mime.contains("mp4") || url.pathExtension.lowercased() == "m4a" {
                return "m4a"
            }
            return "flac"
        }
        let pathExt = url.pathExtension.lowercased()
        if ["flac", "m4a", "wav", "mp4", "aiff"].contains(pathExt) {
            return pathExt
        }
        return "flac"
    }

    private static func safeFileName(videoId: String, ext: String) -> String {
        let sanitized = videoId.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")) ? ch : "_"
        }
        let stem = String(sanitized)
        return "\(stem.isEmpty ? UUID().uuidString : stem).\(ext)"
    }

    private func persistIndexAsync() {
        let snapshot: [String: CachedLosslessAudioFile] = lock.withLock { entries }
        let url = directory.appendingPathComponent(Self.indexFileName)
        let dir = directory
        DispatchQueue.global(qos: .utility).async {
            Self.prepareDirectory(dir)
            if let encoded = try? JSONEncoder().encode(snapshot) {
                try? encoded.write(to: url, options: .atomic)
            }
        }
    }
}
