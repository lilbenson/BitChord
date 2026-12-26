import AVFoundation
import PlaybackPolicy

/// Audio-session events the engine reacts to. On iOS the engine observes `AVAudioSession` itself
/// and feeds them to ``AudioPlayerEngine/handleAudioSessionEvent(_:)``; the method is public so a
/// macOS host (or a test) can drive the same logic.
public enum AudioSessionEvent: Hashable, Sendable {
    /// A call, alarm or another app took the audio. The system has already stopped our output.
    case interruptionBegan
    /// The interruption is over. `shouldResume` is the system's hint that resuming is appropriate.
    case interruptionEnded(shouldResume: Bool)
    /// The output in use went away — headphones unplugged, a Bluetooth device disconnected. The
    /// iOS form of Android's "becoming noisy": pause rather than blare out of the speaker.
    case outputDeviceUnavailable
    /// The media server restarted; every player object is invalid and must be rebuilt.
    case mediaServicesReset
}

/// The hardware sample rate to ask the audio session for.
///
/// Ask for the track's native rate on USB and wired headphone/line-out routes. Some adapters
/// are exposed as wired rather than USB. Leave speaker, Bluetooth, AirPlay and other routes to
/// the system. The preference is not a guarantee that the hardware accepts the rate.
enum PreferredSampleRatePolicy {
    static func preferredSampleRate(outputs: [AudioRouting.Kind], trackSampleRate: Double?) -> Double? {
        guard !outputs.isEmpty, outputs.allSatisfy({ $0 == .usb || $0 == .wired }),
              let rate = trackSampleRate, rate.isFinite, rate >= 8_000 else { return nil }
        return rate
    }

    /// A saved preference may outlive an interruption or a route change without being honoured
    /// by the hardware. Compare actual rate only when active; inactive readbacks can be stale.
    static func needsRequest(target: Double, preferred: Double, actual: Double, isActive: Bool) -> Bool {
        abs(preferred - target) >= 0.5 || (isActive && abs(actual - target) >= 0.5)
    }
}

#if os(iOS)
/// What the engine needs of its audio session. The real one is ``AudioSessionController``; a
/// test substitutes a fake to watch the rate request it receives.
@MainActor
protocol AudioSessionControlling: AnyObject {
    var trackSampleRate: Double? { get set }
    func activate()
    func allowMultichannelContent()
    func mediaServicesWereReset()
}

extension AudioSessionController: AudioSessionControlling {}

/// Owns the app's `AVAudioSession`: `.playback` so music continues with the screen locked and the
/// ring/silent switch on (with `UIBackgroundModes` `audio` in the app's Info.plist), long-form
/// routing so AirPlay and the system route picker treat the app as a music player.
@MainActor
final class AudioSessionController {
    private let session = AVAudioSession.sharedInstance()
    private var observers: [NSObjectProtocol] = []
    private let onEvent: @MainActor (AudioSessionEvent) -> Void
    private var isActive = false
    /// What the session's preferred rate was before the engine asked for a track's rate, restored
    /// when the route stops being USB or wired.
    private var originalPreferredSampleRate: Double?
    /// Distinguish a real output change from notifications caused by our own rate request.
    private var lastRouteIDs: Set<String> = []

    /// The sample rate of the track playing now. On an eligible wired route the session is asked for it.
    var trackSampleRate: Double? {
        didSet {
            guard trackSampleRate != oldValue else { return }
            applyPreferredSampleRate()
        }
    }

    init(onEvent: @escaping @MainActor (AudioSessionEvent) -> Void) {
        self.onEvent = onEvent
        configure()
        observe()
    }

    func configure() {
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        } catch {
            PlaybackLog.warning("audio session category refused: \(error)")
        }
    }

    /// Activated when playback starts rather than at launch, so opening the app doesn't stop what
    /// another app is playing.
    func activate() {
        guard !isActive else { return }
        do {
            try session.setActive(true)
            isActive = true
            // The route and hardware rate are authoritative only after activation. Recheck once
            // even when the old preferred value already matches (e.g. after an interruption).
            applyPreferredSampleRate()
        } catch {
            PlaybackLog.warning("audio session activation refused: \(error)")
        }
    }

    /// Declares that the app plays multichannel content, so Dolby Atmos reaches an HDMI or AirPlay
    /// receiver as multichannel and AirPods can spatialize it, instead of being folded to stereo.
    func allowMultichannelContent() {
        guard !session.supportsMultichannelContent else { return }
        do {
            try session.setSupportsMultichannelContent(true)
        } catch {
            PlaybackLog.warning("multichannel content refused: \(error)")
        }
    }

    /// What a media-services reset leaves: a session that is no longer active, with its category and
    /// preferred rate gone. Set up again here, and activated by the next ``activate()``.
    func mediaServicesWereReset() {
        isActive = false
        originalPreferredSampleRate = nil
        lastRouteIDs = []
        configure()
        applyPreferredSampleRate()
    }

    private func applyPreferredSampleRate() {
        let ports = AudioRouting.currentPorts(session: session)
        let outputs = ports.compactMap { AudioRouting.kind(of: $0.type) }
        lastRouteIDs = Set(ports.map(\.uid))
        if let rate = PreferredSampleRatePolicy.preferredSampleRate(outputs: outputs, trackSampleRate: trackSampleRate) {
            if PreferredSampleRatePolicy.needsRequest(
                target: rate, preferred: session.preferredSampleRate, actual: session.sampleRate, isActive: isActive
            ) {
                if originalPreferredSampleRate == nil { originalPreferredSampleRate = session.preferredSampleRate }
                do {
                    try session.setPreferredSampleRate(rate)
                } catch {
                    PlaybackLog.warning("wired/USB route: \(rate) Hz refused: \(error)")
                }
            }
            logSampleRateReadBack(requested: rate, on: outputs)
        } else if let original = originalPreferredSampleRate {
            originalPreferredSampleRate = nil
            // 0 is the session's "no preference"; a refusal leaves the system's working rate.
            try? session.setPreferredSampleRate(original)
        }
        if isActive {
            AudioOutputStatus.shared.refreshFromAudioSession(session)
        }
    }

    /// Read the actual hardware rate, not just the preferred value. On an inactive session the
    /// old rate is only a diagnostic; activate() checks again when the session is active.
    private func logSampleRateReadBack(requested rate: Double, on outputs: [AudioRouting.Kind]) {
        let route = outputs.map(\.routeName).joined(separator: "+")
        let pending = isActive ? "" : " (session not active yet)"
        PlaybackLog.debug("wired/USB route: preferred \(rate) Hz; session now \(session.sampleRate) Hz on \(route)\(pending)")
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            guard let event = Self.interruptionEvent(note.userInfo) else { return }
            MainActor.assumeIsolated {
                if case .interruptionBegan = event { self?.isActive = false }
                self?.onEvent(event)
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            MainActor.assumeIsolated {
                // Follow genuine output changes, but do not re-request for a same-route clock
                // configuration notification: unsupported rates could otherwise produce a loop.
                if let self {
                    let routeIDs = Set(AudioRouting.currentPorts(session: self.session).map(\.uid))
                    if routeIDs != self.lastRouteIDs || reason == .newDeviceAvailable || reason == .oldDeviceUnavailable {
                        self.applyPreferredSampleRate()
                    } else if self.isActive {
                        AudioOutputStatus.shared.refreshFromAudioSession(self.session)
                    }
                }
                if reason == .oldDeviceUnavailable { self?.onEvent(.outputDeviceUnavailable) }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onEvent(.mediaServicesReset) }
        })
    }

    nonisolated static func interruptionEvent(_ info: [AnyHashable: Any]?) -> AudioSessionEvent? {
        guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        switch type {
        case .began:
            // An interruption reported because the app was suspended is history, not a new event:
            // the audio stopped while the app wasn't running and there is nothing to pause now.
            if let reason = info?[AVAudioSessionInterruptionReasonKey] as? UInt,
               AVAudioSession.InterruptionReason(rawValue: reason) == .appWasSuspended {
                return nil
            }
            return .interruptionBegan
        case .ended:
            let options = (info?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            return .interruptionEnded(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}
#endif
