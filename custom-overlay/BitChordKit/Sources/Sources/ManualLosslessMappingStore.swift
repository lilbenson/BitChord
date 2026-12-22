import BitChordCore
import Foundation

/// A user's explicit permanent binding from a YouTube `videoId` to a specific lossless source
/// track, persisted under `Application Support/ManualLossless/mappings.json`.
public struct ManualLosslessMapping: Codable, Hashable, Sendable {
    public var videoId: String
    public var sourceConfigId: String
    public var sourceDisplayName: String
    public var trackId: String
    public var title: String
    public var artist: String
    public var albumName: String?
    public var durationText: String?
    public var formatLabel: String?
    public var updatedAt: Date

    public init(
        videoId: String,
        sourceConfigId: String,
        sourceDisplayName: String,
        trackId: String,
        title: String,
        artist: String,
        albumName: String? = nil,
        durationText: String? = nil,
        formatLabel: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.videoId = videoId
        self.sourceConfigId = sourceConfigId
        self.sourceDisplayName = sourceDisplayName
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.albumName = albumName
        self.durationText = durationText
        self.formatLabel = formatLabel
        self.updatedAt = updatedAt
    }
}

/// Identifies the currently active non-YouTube track `(sourceConfigId, trackId)` serving a
/// YouTube `videoId` in this session so the version picker can display a checkmark on it.
public struct ActiveLosslessTrack: Hashable, Sendable {
    public var sourceConfigId: String
    public var trackId: String

    public init(sourceConfigId: String, trackId: String) {
        self.sourceConfigId = sourceConfigId
        self.trackId = trackId
    }
}

/// One candidate recording returned by an enabled lossless-capable source for the manual picker.
public struct LosslessCandidate: Identifiable, Hashable, Sendable {
    public var id: String { "\(sourceConfigId)::\(trackId)" }
    public var sourceConfigId: String
    public var sourceDisplayName: String
    public var trackId: String
    public var title: String
    public var artist: String
    public var albumName: String?
    public var thumbnailUrl: String?
    public var durationText: String?
    public var durationSec: Int?
    public var isExplicit: Bool
    public var sourceQuality: SourceQuality?
    public var qualityLabel: String

    public init(
        sourceConfigId: String,
        sourceDisplayName: String,
        trackId: String,
        title: String,
        artist: String,
        albumName: String? = nil,
        thumbnailUrl: String? = nil,
        durationText: String? = nil,
        durationSec: Int? = nil,
        isExplicit: Bool = false,
        sourceQuality: SourceQuality? = nil,
        qualityLabel: String
    ) {
        self.sourceConfigId = sourceConfigId
        self.sourceDisplayName = sourceDisplayName
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.albumName = albumName
        self.thumbnailUrl = thumbnailUrl
        self.durationText = durationText
        self.durationSec = durationSec
        self.isExplicit = isExplicit
        self.sourceQuality = sourceQuality
        self.qualityLabel = qualityLabel
    }

    /// Formats a resolved ``StreamFormat`` into a concise label such as `24-bit / 96kHz FLAC`.
    public static func formatSpecLabel(from format: StreamFormat) -> String {
        if format.isDolbyAtmos { return "Dolby Atmos" }
        var specParts: [String] = []
        if let bitDepth = format.bitDepth, bitDepth > 0 {
            specParts.append("\(bitDepth)-bit")
        }
        if let sampleRateHz = format.sampleRateHz, sampleRateHz > 0 {
            let khzRaw: String = String(format: "%.1f", Double(sampleRateHz) / 1_000.0)
            let khz: String = khzRaw.hasSuffix(".0") ? String(khzRaw.dropLast(2)) : khzRaw
            specParts.append("\(khz)kHz")
        }
        let codec: String = (format.codec?.nonBlank ?? "").uppercased()
        if !specParts.isEmpty {
            let joined: String = specParts.joined(separator: " / ")
            return codec.isEmpty ? joined : "\(joined) \(codec)"
        }
        if let kbps = format.kbps, kbps > 0, format.isLossless != true {
            return codec.isEmpty ? "\(kbps) kbps" : "\(codec) \(kbps) kbps"
        }
        if !codec.isEmpty {
            return format.isHiRes ? "Hi-Res \(codec)" : codec
        }
        return format.isLossless == true ? "FLAC" : "Lossless"
    }

    /// Formats an initial search-row quality hint before `/stream` metadata is probed.
    public static func formatHintLabel(
        audioQuality: String,
        format: String,
        isDolbyAtmos: Bool,
        fallback: SourceQuality?
    ) -> String {
        if isDolbyAtmos || fallback == .dolby { return "Dolby Atmos" }
        let upperQuality: String = audioQuality.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let upperFormat: String = format.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let combined: String = "\(upperQuality) \(upperFormat)"
        let codec: String
        if combined.contains("ALAC") {
            codec = "ALAC"
        } else if combined.contains("WAV") {
            codec = "WAV"
        } else if combined.contains("FLAC") || fallback == .hiRes || fallback == .lossless || combined.contains("LOSSLESS") {
            codec = "FLAC"
        } else if !upperFormat.isEmpty {
            codec = upperFormat
        } else {
            codec = ""
        }
        if fallback == .hiRes || combined.contains("HI_RES") || combined.contains("HI-RES") || combined.contains("HIRES") || combined.contains("24-BIT") || combined.contains("24BIT") {
            return codec.isEmpty ? "Hi-Res FLAC" : "Hi-Res \(codec)"
        }
        if !codec.isEmpty { return codec }
        switch fallback {
        case .hiRes: return "Hi-Res FLAC"
        case .lossless: return "FLAC"
        case .dolby: return "Dolby Atmos"
        case .high: return "High"
        case .low: return "Standard"
        case nil: return "Lossless"
        }
    }
}

/// Thread-safe persistent store for manual `YouTube videoId -> lossless source track` bindings,
/// plus an in-memory map of which addon track is actively serving each `videoId` this session.
public final class ManualLosslessMappingStore: @unchecked Sendable {
    public static let shared = ManualLosslessMappingStore()

    private static let fileName = "mappings.json"
    private let store: JSONFileStore
    private let lock = NSLock()
    private var mappings: [String: ManualLosslessMapping] = [:]
    /// Confirmed tracks actually playing in the audio pipeline right now (drives picker checkmarks).
    private var activeTracks: [String: ActiveLosslessTrack] = [:]
    /// Resolved candidates awaiting audio pipeline confirmation (promoted to `activeTracks` only
    /// once playback actually switches to the lossless rendition).
    private var pendingTracks: [String: ActiveLosslessTrack] = [:]

    public init(store: JSONFileStore = .applicationSupport("ManualLossless", excludedFromBackup: false)) {
        self.store = store
        if let loaded = try? store.load([String: ManualLosslessMapping].self, from: Self.fileName) {
            self.mappings = loaded
        }
    }

    public func mapping(for videoId: String) -> ManualLosslessMapping? {
        guard !videoId.isEmpty else { return nil }
        return lock.withLock { mappings[videoId] }
    }

    public func hasMapping(for videoId: String) -> Bool {
        mapping(for: videoId) != nil
    }

    public func set(_ mapping: ManualLosslessMapping) {
        guard !mapping.videoId.isEmpty else { return }
        let snapshot: [String: ManualLosslessMapping] = lock.withLock {
            mappings[mapping.videoId] = mapping
            return mappings
        }
        persist(snapshot)
    }

    public func updateFormatLabel(_ label: String, for videoId: String, sourceConfigId: String, trackId: String) {
        guard !videoId.isEmpty, !label.isEmpty else { return }
        let snapshot: [String: ManualLosslessMapping]? = lock.withLock {
            guard var existing = mappings[videoId],
                  existing.sourceConfigId == sourceConfigId,
                  existing.trackId == trackId,
                  existing.formatLabel != label else { return nil }
            existing.formatLabel = label
            existing.updatedAt = Date()
            mappings[videoId] = existing
            return mappings
        }
        if let snapshot { persist(snapshot) }
    }

    public func remove(for videoId: String) {
        guard !videoId.isEmpty else { return }
        let snapshot: [String: ManualLosslessMapping]? = lock.withLock {
            guard mappings.removeValue(forKey: videoId) != nil else { return nil }
            return mappings
        }
        if let snapshot { persist(snapshot) }
    }

    /// Records a matched candidate prior to audio pipeline handoff; call
    /// ``confirmCandidateAsActive(videoId:)`` only after the audio pipeline actually switches.
    public func recordCandidate(videoId: String, sourceConfigId: String, trackId: String) {
        guard !videoId.isEmpty, !sourceConfigId.isEmpty, !trackId.isEmpty else { return }
        lock.withLock {
            if pendingTracks.count > 256 { pendingTracks.removeAll() }
            pendingTracks[videoId] = ActiveLosslessTrack(sourceConfigId: sourceConfigId, trackId: trackId)
        }
    }

    /// Promotes the most recent pending candidate for `videoId` into ``activeTracks`` once the
    /// audio pipeline has confirmed lossless playback. Returns true if promoted.
    @discardableResult
    public func confirmCandidateAsActive(videoId: String) -> Bool {
        guard !videoId.isEmpty else { return false }
        return lock.withLock {
            guard let pending = pendingTracks.removeValue(forKey: videoId) else { return false }
            if activeTracks.count > 256 { activeTracks.removeAll() }
            activeTracks[videoId] = pending
            return true
        }
    }

    public func clearPending(videoId: String) {
        guard !videoId.isEmpty else { return }
        _ = lock.withLock { pendingTracks.removeValue(forKey: videoId) }
    }

    public func recordActive(videoId: String, sourceConfigId: String, trackId: String) {
        guard !videoId.isEmpty, !sourceConfigId.isEmpty, !trackId.isEmpty else { return }
        lock.withLock {
            pendingTracks.removeValue(forKey: videoId)
            if activeTracks.count > 256 { activeTracks.removeAll() }
            activeTracks[videoId] = ActiveLosslessTrack(sourceConfigId: sourceConfigId, trackId: trackId)
        }
    }

    public func activeTrack(for videoId: String) -> ActiveLosslessTrack? {
        guard !videoId.isEmpty else { return nil }
        return lock.withLock { activeTracks[videoId] }
    }

    public func clearActive(videoId: String) {
        guard !videoId.isEmpty else { return }
        lock.withLock {
            activeTracks.removeValue(forKey: videoId)
            pendingTracks.removeValue(forKey: videoId)
        }
    }

    private func persist(_ snapshot: [String: ManualLosslessMapping]) {
        do {
            try store.save(snapshot, to: Self.fileName)
        } catch {
            SourcesLog.w("failed to persist manual lossless mappings", error: error)
        }
    }
}
