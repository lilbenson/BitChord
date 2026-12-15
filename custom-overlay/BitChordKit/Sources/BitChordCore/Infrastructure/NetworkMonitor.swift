import Foundation
import Network
import Observation
#if canImport(UIKit)
import UIKit
#endif

// Replaces AppSettings.watchConnection / meteredConnection (ConnectivityManager callbacks) with
// NWPathMonitor (PORTING §4: "Network type").

/// The connection in hand, as the quality ceilings, the Wi-Fi-only download gate and the canvas
/// switch need it.
public struct NetworkStatus: Hashable, Sendable {
    public enum Interface: String, Hashable, Sendable {
        case wifi, cellular, wired, other
    }

    /// The interface the default route uses; nil when offline.
    public var interface: Interface?
    /// Cellular, or another metered connection.
    public var isExpensive: Bool
    /// Low Data Mode is on for this network.
    public var isConstrained: Bool

    public init(interface: Interface?, isExpensive: Bool = false, isConstrained: Bool = false) {
        self.interface = interface
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public var isOnline: Bool { interface != nil }

    /// Whether the connection is metered (cellular), or nil while offline.
    /// Active Wi-Fi and wired Ethernet explicitly report `false` so standby cellular paths or VPN
    /// `isExpensive` flags never misclassify Wi-Fi as cellular.
    public var isMetered: Bool? {
        guard isOnline else { return nil }
        if interface == .wifi || interface == .wired { return false }
        if interface == .cellular { return true }
        return isExpensive || isConstrained
    }

    public static let offline = NetworkStatus(interface: nil)
    public static let wifi = NetworkStatus(interface: .wifi)
    public static let cellular = NetworkStatus(interface: .cellular, isExpensive: true)
}

/// Something that knows the current ``NetworkStatus``. ``NetworkMonitor`` in the app; tests use
/// `FakeNetworkMonitor` from BitChordTestSupport.
public protocol NetworkStatusProviding: AnyObject, Sendable {
    /// The latest known status. Safe to read from any thread.
    var status: NetworkStatus { get }
    /// Yields the current status immediately, then every change, until the task is cancelled.
    func statusUpdates() -> AsyncStream<NetworkStatus>
    /// Re-evaluates the underlying network path asynchronously.
    func refreshNow()
    /// Actively re-evaluates the underlying network path right away and returns the latest status.
    @discardableResult
    func refreshStatus() -> NetworkStatus
}

public extension NetworkStatusProviding {
    func refreshNow() {}

    @discardableResult
    func refreshStatus() -> NetworkStatus { status }
}

/// Watches the default route with `NWPathMonitor`.
///
/// Observable: SwiftUI views reading ``status`` update when it changes (notifications are delivered
/// on the main thread). Non-UI code reads ``status`` directly or iterates ``statusUpdates()``.
/// Also re-reads `monitor.currentPath` whenever the app returns to the foreground or becomes active
/// (e.g. closing Control Center or returning from Settings) so Wi-Fi ↔ Cellular switches reflect
/// with zero delay.
public final class NetworkMonitor: NetworkStatusProviding, Observable, @unchecked Sendable {
    private let monitor: NWPathMonitor
    private let queue = DispatchQueue(label: "com.music.bitchord.network-monitor")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let lock = NSLock()
    private var current = NetworkStatus.offline
    private var hasReceivedPathUpdate = false
    private var continuations: [UUID: AsyncStream<NetworkStatus>.Continuation] = [:]
    private let registrar = ObservationRegistrar()
    #if canImport(UIKit)
    private var lifecycleObservers: [NSObjectProtocol] = []
    #endif

    public init() {
        monitor = NWPathMonitor()
        queue.setSpecific(key: queueKey, value: 1)
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.hasReceivedPathUpdate = true }
            self.publish(Self.status(of: path))
        }
        monitor.start(queue: queue)
        refreshNow()
        #if canImport(UIKit)
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.willEnterForegroundNotification,
            UIApplication.didBecomeActiveNotification,
        ]
        lifecycleObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshNow()
            }
        }
        #endif
    }

    deinit {
        #if canImport(UIKit)
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        #endif
        monitor.cancel()
        lock.withLock { continuations.values.forEach { $0.finish() } }
    }

    public var status: NetworkStatus {
        registrar.access(self, keyPath: \.status)
        return lock.withLock { current }
    }

    /// Re-evaluates `monitor.currentPath` immediately and pushes any state change onto observers
    /// and `@MainActor` SwiftUI views.
    public func refreshNow() {
        queue.async { [weak self] in
            guard let self else { return }
            self.publish(Self.status(of: self.monitor.currentPath))
        }
    }

    /// Synchronously reads `monitor.currentPath` on the monitor queue (prioritizing active Wi-Fi)
    /// and updates the cached status immediately so callers (such as Play/Next/Previous/Replay)
    /// observe the latest network state on the very same call.
    @discardableResult
    public func refreshStatus() -> NetworkStatus {
        let evaluate: () -> NetworkStatus = { [self] in
            let path: NWPath = self.monitor.currentPath
            let fresh: NetworkStatus = Self.status(of: path)
            let ready: Bool = path.status == .satisfied || self.lock.withLock { self.hasReceivedPathUpdate }
            guard ready else { return self.lock.withLock { self.current } }
            self.publish(fresh)
            return fresh
        }
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return evaluate()
        }
        return queue.sync(execute: evaluate)
    }

    public func statusUpdates() -> AsyncStream<NetworkStatus> {
        AsyncStream { continuation in
            let id = UUID()
            // The initial value goes out under the lock: `publish` yields after taking it, so a path
            // update landing in between can't be delivered ahead of the older value it replaces.
            lock.withLock {
                continuations[id] = continuation
                continuation.yield(current)
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = self.lock.withLock { self.continuations.removeValue(forKey: id) }
            }
        }
    }

    /// Stops watching. The last status stays readable.
    public func cancel() {
        monitor.cancel()
    }

    private func publish(_ status: NetworkStatus) {
        let listeners: [AsyncStream<NetworkStatus>.Continuation]? = lock.withLock {
            guard current != status else { return nil }
            current = status
            return Array(continuations.values)
        }
        guard let listeners else { return }
        listeners.forEach { $0.yield(status) }
        // SwiftUI expects observation changes on the main thread; the value itself is already
        // readable (under the lock) by the time views re-read it.
        DispatchQueue.main.async { [self] in
            registrar.withMutation(of: self, keyPath: \.status) {}
        }
    }

    /// Maps an `NWPath` to `NetworkStatus`.
    /// Checks `path.status == .satisfied && path.usesInterfaceType(.wifi)` with highest priority so
    /// an active Wi-Fi connection is never misreported as cellular by a simultaneous `.cellular`
    /// interface or `isExpensive` flag.
    static func status(of path: NWPath) -> NetworkStatus {
        guard path.status == .satisfied else { return .offline }
        if path.usesInterfaceType(.wifi) {
            return NetworkStatus(interface: .wifi, isExpensive: false, isConstrained: false)
        }
        if path.usesInterfaceType(.wiredEthernet) {
            return NetworkStatus(interface: .wired, isExpensive: false, isConstrained: false)
        }
        if path.usesInterfaceType(.cellular) {
            return NetworkStatus(interface: .cellular, isExpensive: true, isConstrained: path.isConstrained)
        }
        return NetworkStatus(interface: .other, isExpensive: path.isExpensive, isConstrained: path.isConstrained)
    }
}
