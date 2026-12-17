import Darwin
import Foundation
import Network

/// Point-in-time connectivity and VPN state used by `P2PNetworkGuard`.
public struct P2PNetworkSnapshot: Sendable, Equatable {
    public var isConnected: Bool
    public var isCellular: Bool
    public var isWiFi: Bool
    public var isVPNActive: Bool
    public var activeVPNInterfaces: [String]

    public init(
        isConnected: Bool = true,
        isCellular: Bool = false,
        isWiFi: Bool = true,
        isVPNActive: Bool = false,
        activeVPNInterfaces: [String] = []
    ) {
        self.isConnected = isConnected
        self.isCellular = isCellular
        self.isWiFi = isWiFi
        self.isVPNActive = isVPNActive
        self.activeVPNInterfaces = activeVPNInterfaces
    }
}

public enum P2PGuardBlockReason: String, Sendable, Equatable, Hashable {
    case vpnRequired
    case wifiRequired
}

public enum P2PGuardDecision: Sendable, Equatable, Hashable {
    case allowed
    case blocked(P2PGuardBlockReason)

    public var isAllowed: Bool {
        self == .allowed
    }

    public var blockReason: P2PGuardBlockReason? {
        if case .blocked(let reason) = self {
            return reason
        }
        return nil
    }
}

/// Enforces the P2P safety toggles from `AppSettings`: VPN-only P2P and
/// Wi-Fi-only P2P. Local files and direct HTTP Streams are always allowed.
public final class P2PNetworkGuard: @unchecked Sendable {
    public typealias SnapshotProvider = @Sendable () -> P2PNetworkSnapshot

    private let snapshotProvider: SnapshotProvider
    private let monitor: LiveNetworkMonitor?

    /// Deterministic provider for tests.
    public init(snapshotProvider: @escaping SnapshotProvider) {
        self.snapshotProvider = snapshotProvider
        self.monitor = nil
    }

    /// Production guard backed by `NWPathMonitor` plus live BSD interface
    /// inspection for active VPN tunnels.
    public init() {
        let liveMonitor = LiveNetworkMonitor()
        liveMonitor.start()
        self.monitor = liveMonitor
        self.snapshotProvider = { liveMonitor.snapshot() }
    }

    deinit {
        monitor?.cancel()
    }

    public func currentSnapshot() -> P2PNetworkSnapshot {
        snapshotProvider()
    }

    public func evaluate(stream: Stream, settings: AppSettings) -> P2PGuardDecision {
        guard stream.isTorrent else {
            return .allowed
        }
        return decision(settings: settings)
    }

    /// Whether P2P traffic in general is allowed by the current network
    /// snapshot and safety toggles (used to gate engine warm-start / DHT).
    public func decision(settings: AppSettings) -> P2PGuardDecision {
        let snapshot = snapshotProvider()
        if settings.vpnOnlyP2P && !snapshot.isVPNActive {
            return .blocked(.vpnRequired)
        }
        if settings.wifiOnlyP2P && snapshot.isCellular {
            return .blocked(.wifiRequired)
        }
        return .allowed
    }

    // MARK: - BSD VPN interface detection

    /// Detects active point-to-point tunnels (`utun*` with
    /// `IFF_UP | IFF_RUNNING | IFF_POINTOPOINT` and a non-loopback,
    /// non-link-local address) as well as `ipsec*`, `ppp*`, `wg*`, and
    /// `tailscale*` interfaces.
    public static func detectActiveVPNInterfaces() -> [String] {
        var interfaceList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaceList) == 0, let first = interfaceList else {
            return []
        }
        defer { freeifaddrs(first) }

        var activeNames = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = cursor {
            defer { cursor = interface.pointee.ifa_next }

            guard let namePointer = interface.pointee.ifa_name,
                  let addressPointer = interface.pointee.ifa_addr else {
                continue
            }
            let flags = interface.pointee.ifa_flags
            guard (flags & UInt32(IFF_UP)) != 0,
                  (flags & UInt32(IFF_RUNNING)) != 0 else {
                continue
            }

            let name = String(cString: namePointer)
            let family = addressPointer.pointee.sa_family
            guard family == sa_family_t(AF_INET) || family == sa_family_t(AF_INET6) else {
                continue
            }
            guard hasRoutableTunnelAddress(addressPointer) else {
                continue
            }

            let isUTun = name.hasPrefix("utun")
            let isNamedTunnel = name.hasPrefix("ipsec")
                || name.hasPrefix("ppp")
                || name.hasPrefix("wg")
                || name.hasPrefix("tailscale")

            if isUTun {
                guard (flags & UInt32(IFF_POINTOPOINT)) != 0 else { continue }
                activeNames.insert(name)
            } else if isNamedTunnel {
                activeNames.insert(name)
            }
        }
        return activeNames.sorted()
    }

    private static func hasRoutableTunnelAddress(
        _ addressPointer: UnsafePointer<sockaddr>
    ) -> Bool {
        switch addressPointer.pointee.sa_family {
        case sa_family_t(AF_INET):
            let addr = addressPointer
                .withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let raw = UInt32(bigEndian: addr.sin_addr.s_addr)
            let first = UInt8((raw >> 24) & 0xff)
            let second = UInt8((raw >> 16) & 0xff)
            if first == 0 || first == 127 { return false }
            if first == 169 && second == 254 { return false }
            return true
        case sa_family_t(AF_INET6):
            var addr = addressPointer
                .withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
            let bytes = withUnsafeBytes(of: &addr.sin6_addr) { Array($0) }
            guard bytes.count == 16 else { return false }
            if bytes.allSatisfy({ $0 == 0 }) { return false }
            if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }
            // Link-local fe80::/10.
            if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return false }
            // Multicast ff00::/8.
            if bytes[0] == 0xff { return false }
            return true
        default:
            return false
        }
    }
}

private final class LiveNetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "app.vesper.p2p-network-monitor", qos: .utility)
    private let lock = NSLock()
    private var isConnected = true
    private var isCellular = false
    private var isWiFi = true

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let connected = path.status == .satisfied
            let cellular = path.usesInterfaceType(.cellular)
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            self.lock.lock()
            self.isConnected = connected
            self.isCellular = cellular
            self.isWiFi = wifi
            self.lock.unlock()
        }
        monitor.start(queue: queue)
    }

    func snapshot() -> P2PNetworkSnapshot {
        let vpnInterfaces = P2PNetworkGuard.detectActiveVPNInterfaces()
        lock.lock()
        let connected = isConnected
        let cellular = isCellular
        let wifi = isWiFi
        lock.unlock()
        return P2PNetworkSnapshot(
            isConnected: connected,
            isCellular: cellular,
            isWiFi: wifi,
            isVPNActive: !vpnInterfaces.isEmpty,
            activeVPNInterfaces: vpnInterfaces
        )
    }

    func cancel() {
        monitor.cancel()
    }
}
