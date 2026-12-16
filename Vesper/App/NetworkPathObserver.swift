import Foundation
import Network

/// Shared observer for system network path changes (Wi-Fi <-> cellular,
/// offline -> online, interface switches). Consumers use it to forget a
/// remembered TMDB host or to retry a failed load when connectivity changes.
public final class NetworkPathObserver: @unchecked Sendable {
    public static let shared = NetworkPathObserver()

    private let lock = NSLock()
    private var handlers: [UUID: @Sendable (Bool) -> Void] = [:]
    private let monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "app.vesper.network-path-observer", qos: .utility)
    private var hasBaseline = false
    private var isSatisfied = true
    private var pathSignature = ""

    /// Pass `watchesSystemPath: false` in tests and drive changes through
    /// `simulatePathChange(isSatisfied:)`.
    public init(watchesSystemPath: Bool = true) {
        guard watchesSystemPath else {
            monitor = nil
            return
        }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            self?.handleSystemPath(path)
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor?.cancel()
    }

    @discardableResult
    public func addObserver(_ handler: @escaping @Sendable (Bool) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        handlers[id] = handler
        lock.unlock()
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    public var currentIsSatisfied: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isSatisfied
    }

    /// Simulates a path change for observers created with
    /// `watchesSystemPath: false` (tests only).
    public func simulatePathChange(isSatisfied: Bool = true) {
        lock.lock()
        hasBaseline = true
        self.isSatisfied = isSatisfied
        pathSignature = "simulated-\(UUID().uuidString)"
        let callbacks = Array(handlers.values)
        lock.unlock()
        for callback in callbacks {
            callback(isSatisfied)
        }
    }

    private func handleSystemPath(_ path: NWPath) {
        let satisfied = path.status == .satisfied
        var interfaces: [String] = []
        if path.usesInterfaceType(.wifi) { interfaces.append("wifi") }
        if path.usesInterfaceType(.cellular) { interfaces.append("cellular") }
        if path.usesInterfaceType(.wiredEthernet) { interfaces.append("wired") }
        if path.usesInterfaceType(.other) { interfaces.append("other") }
        // The gateway tells two Wi-Fi networks apart when the system switches
        // between them without reporting an offline gap.
        let gateways = path.gateways.map { "\($0)" }.sorted().joined(separator: ",")
        let signature = "\(satisfied)|\(interfaces.joined(separator: ","))|\(gateways)"

        lock.lock()
        let hadBaseline = hasBaseline
        let previousSignature = pathSignature
        hasBaseline = true
        isSatisfied = satisfied
        pathSignature = signature
        let callbacks = (hadBaseline && previousSignature != signature)
            ? Array(handlers.values)
            : []
        lock.unlock()

        for callback in callbacks {
            callback(satisfied)
        }
    }
}
