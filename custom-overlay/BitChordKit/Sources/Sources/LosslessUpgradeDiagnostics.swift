#if canImport(AVFoundation) && !os(macOS)
import AVFoundation
#endif
import BitChordCore
import Foundation

/// Gate that permits lossless plugin queries and cache loads only when an external audio output
/// (headphones, USB audio, Bluetooth, AirPlay, CarPlay, Line Out, HDMI/Thunderbolt) is active.
/// Playing over the phone's built-in speaker/receiver skips lossless resolution to conserve quota.
///
/// Caches the route verdict in memory and refreshes only when uninitialized or on
/// `AVAudioSession.routeChangeNotification`, avoiding repeated synchronous `mediaserverd` IPC on
/// `@MainActor` during lossless upgrades and UI animations.
public enum AudioRouteLosslessGate {
    #if canImport(AVFoundation) && !os(macOS)
    private final class RouteCache: @unchecked Sendable {
        static let shared = RouteCache()

        private static let externalPorts: Set<AVAudioSession.Port> = [
            .headphones,
            .usbAudio,
            .bluetoothA2DP,
            .bluetoothHFP,
            .bluetoothLE,
            .airPlay,
            .carAudio,
            .lineOut,
            .HDMI,
            .thunderbolt,
        ]

        private let lock = NSLock()
        private var cachedAllowsLossless: Bool?
        private var observer: NSObjectProtocol?

        private init() {
            observer = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.refresh()
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        var allowsLossless: Bool {
            if let cached = lock.withLock({ cachedAllowsLossless }) {
                return cached
            }
            return refresh()
        }

        @discardableResult
        func refresh() -> Bool {
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            let allowed = !outputs.isEmpty && outputs.contains { Self.externalPorts.contains($0.portType) }
            lock.withLock { cachedAllowsLossless = allowed }
            return allowed
        }
    }
    #endif

    public static var allowsLosslessForCurrentRoute: Bool {
        #if canImport(AVFoundation) && !os(macOS)
        return RouteCache.shared.allowsLossless
        #else
        return true
        #endif
    }
}

/// A passive record of the most recent lossless-upgrade attempt per track, so the Audio Pipeline
/// sheet can say *why* a song stayed on YouTube's AAC instead of just showing the AAC.
///
/// Nothing here takes part in resolving a stream: ``SourceResolver`` reports what it already
/// learned (which plugin was asked, and how it failed) and the UI reads it back. Removing every
/// call into this type leaves playback exactly as it was.
public final class LosslessUpgradeDiagnostics: @unchecked Sendable {
    public static let shared = LosslessUpgradeDiagnostics()

    /// Why one lossless attempt did not end in a lossless stream.
    public enum Reason: Sendable, Equatable {
        /// The quality ceiling for this connection is below Lossless, so lossless was never asked.
        case qualityOff
        /// Playing through the device's built-in speaker/receiver: skipped lossless to save quota.
        case builtInSpeaker
        /// No enabled source to ask. `othersEnabled` is false when no source ranked above YouTube
        /// is enabled at all, true when some are but none of them can serve lossless.
        case noActiveSource(othersEnabled: Bool)
        /// The plugin's server (search, stream or first-bytes probe) answered with this status.
        case http(Int)
        case timeout
        /// The plugin answered but handed back no stream URL (or none the player could open).
        case emptyStream
        /// The plugin's catalogue had no row matching the track.
        case noMatch
        /// The plugin only had a non-lossless copy (summary of its format).
        case lossyOnly(String)
        /// A lossless copy existed but was not better than what is already playing.
        case notBetter(String)
        /// The stream URL was found but its server sent no audio.
        case noAudio
        /// Anything else, in the plugin's own words.
        case error(String)
    }

    /// One plugin's outcome in the latest attempt.
    public struct PluginOutcome: Sendable, Equatable {
        public var plugin: String
        public var reason: Reason
    }

    public struct Attempt: Sendable, Equatable {
        public var date: Date
        /// Set when the attempt never reached any plugin (setting off, nothing enabled).
        public var general: Reason?
        public var outcomes: [PluginOutcome]
    }

    private let lock = NSLock()
    private var attempts: [String: Attempt] = [:]
    private var order: [String] = []
    private static let capacity = 48

    public init() {}

    // MARK: Writing

    /// A new play of `videoId`: forget what the previous attempt said.
    public func begin(videoId: String?) {
        guard let key = Self.key(videoId) else { return }
        mutate(key) { $0 = Attempt(date: Date(), general: nil, outcomes: []) }
    }

    /// The attempt did not reach any plugin.
    public func noteGeneral(videoId: String?, _ reason: Reason) {
        guard let key = Self.key(videoId) else { return }
        mutate(key) {
            $0.date = Date()
            $0.general = reason
        }
    }

    /// One plugin's result; a later result for the same plugin replaces the earlier one.
    public func record(videoId: String?, plugin: String, _ reason: Reason) {
        guard let key = Self.key(videoId) else { return }
        mutate(key) { attempt in
            attempt.date = Date()
            if let index = attempt.outcomes.firstIndex(where: { $0.plugin == plugin }) {
                attempt.outcomes[index].reason = reason
            } else {
                attempt.outcomes.append(PluginOutcome(plugin: plugin, reason: reason))
            }
        }
    }

    /// A plugin that did deliver lossless clears its own failure entry (and the general note).
    public func recordSuccess(videoId: String?, plugin: String) {
        guard let key = Self.key(videoId) else { return }
        mutate(key) { attempt in
            attempt.date = Date()
            attempt.general = nil
            attempt.outcomes.removeAll { $0.plugin == plugin }
        }
    }

    // MARK: Reading

    public func attempt(for videoId: String?) -> Attempt? {
        guard let key = Self.key(videoId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return attempts[key]
    }

    // MARK: Mapping errors

    /// What a thrown error means for the listener: an HTTP status where the text names one, a
    /// timeout, or the error's own words.
    public static func reason(from error: Error) -> Reason {
        if let url = error as? URLError, url.code == .timedOut { return .timeout }
        let text = error.localizedDescription
        if let code = httpStatus(in: text) { return .http(code) }
        if text.localizedCaseInsensitiveContains("rate limit") { return .http(429) }
        if text.localizedCaseInsensitiveContains("timed out") { return .timeout }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return .error(String(trimmed.prefix(80)))
    }

    /// The three digits after the first "HTTP " in `text`, if any (no regular expression needed).
    static func httpStatus(in text: String) -> Int? {
        guard let range = text.range(of: "HTTP ", options: .caseInsensitive) else { return nil }
        let digits = text[range.upperBound...].prefix { $0.isNumber }
        guard digits.count == 3, let code = Int(digits) else { return nil }
        return code
    }

    /// Records why the attempt cannot reach any plugin, when that is already known up front.
    func noteScope(videoId: String?, request: StreamRequest, ranked: [MusicSource]) {
        if request.tier != .lossless {
            noteGeneral(videoId: videoId, .qualityOff)
        } else if ranked.isEmpty {
            noteGeneral(videoId: videoId, .noActiveSource(othersEnabled: false))
        } else if !ranked.contains(where: { $0.kind.canServeLossless }) {
            noteGeneral(videoId: videoId, .noActiveSource(othersEnabled: true))
        }
    }

    // MARK: Storage

    private static func key(_ videoId: String?) -> String? {
        guard let trimmed = videoId?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func mutate(_ key: String, _ change: (inout Attempt) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var attempt = attempts[key] ?? Attempt(date: Date(), general: nil, outcomes: [])
        change(&attempt)
        attempts[key] = attempt
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.capacity {
            attempts[order.removeFirst()] = nil
        }
    }
}

/// Scratch notes one ``SourceResolver/matchAndStream`` call keeps while it runs, so the call can
/// report how it ended without changing what it returns.
final class LosslessProbe: @unchecked Sendable {
    /// A search or stream request that threw.
    var failure: LosslessUpgradeDiagnostics.Reason?
    /// The plugin answered a stream request with nothing.
    var emptyStream = false
}