import Foundation
import VesperTorrent

// MARK: - DTOs

/// One file inside a torrent as reported by the Rust engine.
public struct TorrentFile: Codable, Sendable, Hashable, Identifiable {
    public var index: Int
    public var name: String
    public var length: Int64
    public var included: Bool

    public var id: Int { index }

    public init(index: Int, name: String, length: Int64, included: Bool = true) {
        self.index = index
        self.name = name
        self.length = length
        self.included = included
    }
}

/// Snapshot of a managed torrent's state, stats, peers, and files.
public struct TorrentStatus: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var infoHash: String
    public var name: String?
    /// One of `initializing`, `live`, `paused`, or `error`.
    public var state: String
    public var paused: Bool
    public var finished: Bool
    public var progressBytes: Int64
    public var totalBytes: Int64
    public var uploadedBytes: Int64
    public var downloadSpeedBps: Int64
    public var uploadSpeedBps: Int64
    public var livePeers: Int
    public var seenPeers: Int
    public var error: String?
    public var outputFolder: String
    public var files: [TorrentFile]

    private enum CodingKeys: String, CodingKey {
        case id
        case infoHash
        case name
        case state
        case paused
        case finished
        case progressBytes
        case totalBytes
        case uploadedBytes
        case downloadSpeedBps
        case uploadSpeedBps
        case livePeers
        case seenPeers
        case error
        case outputFolder
        case files
    }

    public init(
        id: Int,
        infoHash: String,
        name: String? = nil,
        state: String,
        paused: Bool,
        finished: Bool,
        progressBytes: Int64,
        totalBytes: Int64,
        uploadedBytes: Int64 = 0,
        downloadSpeedBps: Int64 = 0,
        uploadSpeedBps: Int64 = 0,
        livePeers: Int = 0,
        seenPeers: Int = 0,
        error: String? = nil,
        outputFolder: String = "",
        files: [TorrentFile] = []
    ) {
        self.id = id
        self.infoHash = infoHash
        self.name = name
        self.state = state
        self.paused = paused
        self.finished = finished
        self.progressBytes = progressBytes
        self.totalBytes = totalBytes
        self.uploadedBytes = uploadedBytes
        self.downloadSpeedBps = downloadSpeedBps
        self.uploadSpeedBps = uploadSpeedBps
        self.livePeers = livePeers
        self.seenPeers = seenPeers
        self.error = error
        self.outputFolder = outputFolder
        self.files = files
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        infoHash = try container.decode(String.self, forKey: .infoHash)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? "initializing"
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        finished = try container.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        progressBytes = try container.decodeIfPresent(Int64.self, forKey: .progressBytes) ?? 0
        totalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        uploadedBytes = try container.decodeIfPresent(Int64.self, forKey: .uploadedBytes) ?? 0
        downloadSpeedBps = try container.decodeIfPresent(Int64.self, forKey: .downloadSpeedBps) ?? 0
        uploadSpeedBps = try container.decodeIfPresent(Int64.self, forKey: .uploadSpeedBps) ?? 0
        livePeers = try container.decodeIfPresent(Int.self, forKey: .livePeers) ?? 0
        seenPeers = try container.decodeIfPresent(Int.self, forKey: .seenPeers) ?? 0
        error = try container.decodeIfPresent(String.self, forKey: .error)
        outputFolder = try container.decodeIfPresent(String.self, forKey: .outputFolder) ?? ""
        files = try container.decodeIfPresent([TorrentFile].self, forKey: .files) ?? []
    }
}

private struct TorrentListResponse: Decodable {
    var torrents: [TorrentStatus]
}

private struct CachedRangeDTO: Decodable {
    var start: Double
    var end: Double
}

/// Configuration sent to `vesper_engine_start` as camelCase JSON.
public struct TorrentEngineConfig: Codable, Sendable, Equatable {
    public var downloadDir: String?
    public var bindPort: UInt16
    public var listenPort: UInt16
    public var disableDht: Bool
    public var disableTrackers: Bool
    public var ipv4Only: Bool
    public var peerLimit: Int?
    public var concurrentInitLimit: Int?
    /// Directory for librqbit's JSON session persistence and fastresume state.
    public var sessionDir: String?
    /// File used to persist the DHT routing table across launches.
    public var dhtStateFile: String?
    /// How often the DHT routing table is dumped, in seconds.
    public var dhtDumpIntervalSecs: UInt64?
    /// Current app container home directory, used to remap stale persisted paths.
    public var homeDir: String?
    /// Optional initial peers (host:port); used by local-seeder tests.
    public var initialPeers: [String]?

    public static let `default` = TorrentEngineConfig()

    public init(
        downloadDir: String? = nil,
        bindPort: UInt16 = 0,
        listenPort: UInt16 = 0,
        disableDht: Bool = false,
        disableTrackers: Bool = false,
        ipv4Only: Bool = false,
        peerLimit: Int? = 80,
        concurrentInitLimit: Int? = 6,
        sessionDir: String? = nil,
        dhtStateFile: String? = nil,
        dhtDumpIntervalSecs: UInt64? = nil,
        homeDir: String? = nil,
        initialPeers: [String]? = nil
    ) {
        self.downloadDir = downloadDir
        self.bindPort = bindPort
        self.listenPort = listenPort
        self.disableDht = disableDht
        self.disableTrackers = disableTrackers
        self.ipv4Only = ipv4Only
        self.peerLimit = peerLimit
        self.concurrentInitLimit = concurrentInitLimit
        self.sessionDir = sessionDir
        self.dhtStateFile = dhtStateFile
        self.dhtDumpIntervalSecs = dhtDumpIntervalSecs
        self.homeDir = homeDir
        self.initialPeers = initialPeers
    }

    /// Production configuration with session and DHT state kept inside the
    /// app's own storage, excluded from iCloud/iTunes backup.
    public static func persistent(
        baseDirectory: URL,
        downloadsDirectory: URL,
        homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    ) -> TorrentEngineConfig {
        let engineDirectory = baseDirectory.appendingPathComponent("TorrentEngine", isDirectory: true)
        let sessionDirectory = engineDirectory.appendingPathComponent("session", isDirectory: true)
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        Self.excludeFromBackup(engineDirectory)
        Self.excludeFromBackup(sessionDirectory)
        return TorrentEngineConfig(
            downloadDir: downloadsDirectory.path,
            sessionDir: sessionDirectory.path,
            dhtStateFile: engineDirectory.appendingPathComponent("dht.json").path,
            homeDir: homeDirectory.path
        )
    }

    private static func excludeFromBackup(_ url: URL) {
        var directoryURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directoryURL.setResourceValues(values)
    }
}

public enum TorrentEngineError: Error, LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case engineUnavailable
    case startFailed(String)
    case operationFailed(String)
    case invalidResponse(String)
    case p2pTrafficDisallowed

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message):
            return "Invalid torrent engine configuration: \(message)"
        case .engineUnavailable:
            return "The torrent engine is not running."
        case .startFailed(let message):
            return "Failed to start the torrent engine: \(message)"
        case .operationFailed(let message):
            return "Torrent engine operation failed: \(message)"
        case .invalidResponse(let message):
            return "Invalid torrent engine response: \(message)"
        case .p2pTrafficDisallowed:
            return "P2P traffic is blocked by your current network or P2P safety settings."
        }
    }
}

// MARK: - Engine health

/// Outcome of checking the engine's local HTTP server.
public enum TorrentEngineHealth: Equatable, Sendable {
    /// P2P traffic is disallowed; nothing was probed or started.
    case disallowed
    /// No engine was running; nothing was probed or started.
    case notRunning
    /// The local HTTP server answered within the probe timeout.
    case healthy
    /// The local HTTP server was dead; the engine was stopped and started again.
    case restarted
    /// The local HTTP server was dead and the engine could not be started again.
    case restartFailed(String)
}

// MARK: - Protocol

/// Thin control surface over the embedded `librqbit` FFI.
public protocol TorrentEngineProtocol: Sendable {
    func start() async throws -> UInt16
    func httpPort() async throws -> UInt16
    func addMagnet(
        _ magnetURI: String,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus
    func addTorrentBytes(
        _ data: Data,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus
    func streamURL(torrentID: Int, fileIndex: Int) async throws -> URL
    func selectOnlyFile(torrentID: Int, fileIndex: Int) async throws
    func status(torrentID: Int) async throws -> TorrentStatus
    func list() async throws -> [TorrentStatus]
    func pause(torrentID: Int) async throws
    func resume(torrentID: Int) async throws
    func remove(torrentID: Int, deleteFiles: Bool) async throws
    /// Stops all peer traffic for a cached Stream immediately. The concrete
    /// engine keeps the torrent paused in its session so reopening it skips a
    /// full recheck; lightweight engines fall back to removal.
    func endStreamingSession(torrentID: Int) async throws
    /// Sorted, non-overlapping spans of one file that are fully downloaded and
    /// verified on disk, as 0...1 fractions of the file's length.
    func cachedRanges(torrentID: Int, fileIndex: Int) async throws -> [ClosedRange<Double>]
    /// Enables or blocks all P2P traffic. When false the concrete engine stops
    /// any running session and refuses explicit or lazy starts until true.
    func setP2PTrafficAllowed(_ allowed: Bool) async
    /// Whether the backing engine is currently running. Must not start it.
    func isRunning() async -> Bool
    /// Receives changes to `isRunning()`. Default is a no-op for test doubles.
    func observeRunningState(_ handler: @escaping @Sendable (Bool) -> Void) async
    /// Called just before the engine stops by itself because nothing uses it.
    /// Its torrents get new IDs at the next start, so known IDs must be
    /// forgotten here. Default is a no-op for test doubles.
    func observeIdleStop(_ handler: @escaping @Sendable () async -> Void) async
    /// Probes the local HTTP server only while the engine is running and P2P
    /// traffic is allowed, restarting the engine once if the server is dead.
    /// Never starts an engine that was not already running and never probes
    /// while traffic is disallowed. Default is a no-op for test doubles.
    func ensureEngineHealthy() async -> TorrentEngineHealth
    func stop() async
}

public extension TorrentEngineProtocol {
    /// Default no-op so lightweight test doubles only implement the calls
    /// their test actually exercises.
    func selectOnlyFile(torrentID: Int, fileIndex: Int) async throws {}
    func observeIdleStop(_ handler: @escaping @Sendable () async -> Void) async {}
    func endStreamingSession(torrentID: Int) async throws {
        try await remove(torrentID: torrentID, deleteFiles: false)
    }
    func cachedRanges(torrentID: Int, fileIndex: Int) async throws -> [ClosedRange<Double>] { [] }
    func setP2PTrafficAllowed(_ allowed: Bool) async {}
    func isRunning() async -> Bool { false }
    func observeRunningState(_ handler: @escaping @Sendable (Bool) -> Void) async {}
    func ensureEngineHealthy() async -> TorrentEngineHealth { .notRunning }
}

// MARK: - Video file selection

public enum TorrentFileSelector {
    public static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts"
    ]

    public static func isVideoFile(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return videoExtensions.contains(ext)
    }

    public static func isSampleOrTrailer(_ name: String) -> Bool {
        let fileName = (name as NSString).lastPathComponent.lowercased()
        let tokens = fileName
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return tokens.contains { $0 == "sample" || $0 == "trailer" }
    }

    /// Selects the primary video file:
    /// 1. a valid `preferredIndex` that points at a video file,
    /// 2. a video file whose name matches `preferredFileName`,
    /// 3. otherwise the largest video file, ignoring sample/trailer files
    ///    unless they are the only video candidates.
    public static func selectPrimaryVideoFile(
        from files: [TorrentFile],
        preferredIndex: Int? = nil,
        preferredFileName: String? = nil
    ) -> Int? {
        if let preferredIndex,
           let file = files.first(where: { $0.index == preferredIndex }),
           isVideoFile(file.name) {
            return file.index
        }

        let videoFiles = files.filter { isVideoFile($0.name) }
        guard !videoFiles.isEmpty else { return nil }

        if let preferredFileName {
            let trimmed = preferredFileName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let targetFull = trimmed.lowercased()
                let targetName = (trimmed as NSString).lastPathComponent.lowercased()
                if let match = videoFiles.first(where: { file in
                    let full = file.name.lowercased()
                    let name = (file.name as NSString).lastPathComponent.lowercased()
                    return full == targetFull || name == targetName
                }) {
                    return match.index
                }
            }
        }

        let includedVideos = videoFiles.filter(\.included)
        let pool = includedVideos.isEmpty ? videoFiles : includedVideos
        let nonSpecial = pool.filter { !isSampleOrTrailer($0.name) }
        let candidates = nonSpecial.isEmpty ? pool : nonSpecial
        return candidates.max { lhs, rhs in
            if lhs.length != rhs.length {
                return lhs.length < rhs.length
            }
            // Lower index wins ties.
            return lhs.index > rhs.index
        }?.index
    }
}

// MARK: - Concrete FFI engine

private final class EngineHandleBox: @unchecked Sendable {
    var handle: OpaquePointer?

    init(handle: OpaquePointer) {
        self.handle = handle
    }

    func stop() {
        guard let handle else { return }
        self.handle = nil
        vesper_engine_stop(handle)
    }

    deinit {
        stop()
    }
}

/// Actor wrapping the C-FFI torrent engine. The engine is started lazily on
/// the first P2P operation and torn down on `stop()` or deallocation.
public actor TorrentEngine: TorrentEngineProtocol {
    public typealias HealthProbe = @Sendable (_ port: UInt16) async -> Bool

    public let config: TorrentEngineConfig
    private let healthProbe: HealthProbe
    private let healthProbeRetryDelay: TimeInterval
    private var handleBox: EngineHandleBox?
    private var p2pTrafficAllowed = true
    private var runningObservers: [UUID: @Sendable (Bool) -> Void] = [:]
    private var healthCheckTask: Task<TorrentEngineHealth, Never>?
    private let idleStopDelay: TimeInterval
    private var lastUse = ContinuousClock.now
    private var idleStopTask: Task<Void, Never>?
    private var idleStopObservers: [@Sendable () async -> Void] = []

    public init(
        config: TorrentEngineConfig = .default,
        healthProbe: @escaping HealthProbe = { port in
            await TorrentEngine.probeLoopbackHTTPServer(port: port)
        },
        healthProbeRetryDelay: TimeInterval = 0.25,
        idleStopDelay: TimeInterval = 90
    ) {
        self.config = config
        self.idleStopDelay = idleStopDelay
        self.healthProbe = healthProbe
        self.healthProbeRetryDelay = max(0, healthProbeRetryDelay)
    }

    deinit {
        idleStopTask?.cancel()
        handleBox?.stop()
    }

    // MARK: - Lifecycle

    public func start() async throws -> UInt16 {
        let handle = try startIfNeeded()
        return vesper_engine_http_port(handle)
    }

    public func httpPort() async throws -> UInt16 {
        let handle = try startIfNeeded()
        return vesper_engine_http_port(handle)
    }

    public func isRunning() async -> Bool {
        handleBox?.handle != nil
    }

    public func setP2PTrafficAllowed(_ allowed: Bool) async {
        guard p2pTrafficAllowed != allowed else { return }
        p2pTrafficAllowed = allowed
        if !allowed {
            stopRunningEngine()
        }
    }

    public func observeRunningState(_ handler: @escaping @Sendable (Bool) -> Void) async {
        runningObservers[UUID()] = handler
        handler(handleBox?.handle != nil)
    }

    public func stop() async {
        stopRunningEngine()
    }

    // MARK: - Idle stop

    public func observeIdleStop(_ handler: @escaping @Sendable () async -> Void) async {
        idleStopObservers.append(handler)
    }

    /// A running engine is a public DHT node: the longer it stays up, the more
    /// strangers it answers, even with every torrent paused. That keeps the
    /// radio awake for nothing, so an engine nobody uses is stopped. The next
    /// operation starts it again.
    private func scheduleIdleStop() {
        idleStopTask?.cancel()
        let interval = max(0.02, idleStopDelay / 3)
        idleStopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                if await self.stopIfIdle() { return }
            }
        }
    }

    /// Returns whether there is nothing left to watch.
    private func stopIfIdle() async -> Bool {
        guard handleBox?.handle != nil else { return true }
        guard isIdle() else { return false }
        for observer in idleStopObservers { await observer() }
        // Something may have started to use the engine in the meantime.
        guard handleBox?.handle != nil else { return true }
        guard isIdle() else { return false }
        stopRunningEngine()
        return true
    }

    private func isIdle() -> Bool {
        guard let handle = handleBox?.handle,
              healthCheckTask == nil,
              ContinuousClock.now - lastUse >= .seconds(idleStopDelay),
              let torrents = try? listTorrents(handle) else { return false }
        return torrents.allSatisfy { $0.paused || $0.state == "error" }
    }

    // MARK: - Health

    /// Probes the local HTTP server once per call (one retry), only while the
    /// engine is running and P2P traffic is allowed. If the server does not
    /// answer, the engine is stopped and started again; restored torrents come
    /// back paused under new IDs. Concurrent callers share one in-flight check
    /// and all observe the same outcome.
    public func ensureEngineHealthy() async -> TorrentEngineHealth {
        if let inFlight = healthCheckTask {
            return await inFlight.value
        }
        guard p2pTrafficAllowed else { return .disallowed }
        guard let handle = handleBox?.handle else { return .notRunning }

        let task = Task { await self.performHealthCheck(handle: handle) }
        healthCheckTask = task
        let result = await task.value
        healthCheckTask = nil
        return result
    }

    private func performHealthCheck(handle: OpaquePointer) async -> TorrentEngineHealth {
        guard p2pTrafficAllowed else { return .disallowed }
        guard handleBox?.handle == handle else {
            return currentHealthWithoutTouchingEngine()
        }

        let port = vesper_engine_http_port(handle)
        let probe = healthProbe
        let retryDelay = healthProbeRetryDelay
        var alive = false

        for attempt in 0..<2 {
            let answered = await probe(port)
            // Re-check gating and the handle after every suspension point.
            guard p2pTrafficAllowed else { return .disallowed }
            guard handleBox?.handle == handle else {
                return currentHealthWithoutTouchingEngine()
            }
            if answered {
                alive = true
                break
            }
            if attempt == 0, retryDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
                guard p2pTrafficAllowed else { return .disallowed }
                guard handleBox?.handle == handle else {
                    return currentHealthWithoutTouchingEngine()
                }
            }
        }

        if alive { return .healthy }

        guard p2pTrafficAllowed else { return .disallowed }
        guard handleBox?.handle == handle else {
            return currentHealthWithoutTouchingEngine()
        }
        // No suspension point between stopping and starting, so the gate
        // cannot change in between.
        stopRunningEngine()
        do {
            _ = try startIfNeeded()
            return .restarted
        } catch {
            return .restartFailed(error.localizedDescription)
        }
    }

    private func currentHealthWithoutTouchingEngine() -> TorrentEngineHealth {
        guard p2pTrafficAllowed else { return .disallowed }
        return handleBox?.handle == nil ? .notRunning : .healthy
    }

    /// Any HTTP response (including 4xx/5xx) means the local server is alive.
    /// Uses an ephemeral session with proxies disabled and a hard timeout.
    public nonisolated static func probeLoopbackHTTPServer(
        port: UInt16,
        timeout: TimeInterval = 2.0
    ) async -> Bool {
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)/") else {
            return false
        }
        let effectiveTimeout = max(0.05, timeout)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = effectiveTimeout
        configuration.timeoutIntervalForResource = effectiveTimeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = effectiveTimeout
        request.setValue("close", forHTTPHeaderField: "Connection")
        let timeoutNanoseconds = UInt64(effectiveTimeout * 1_000_000_000)

        return await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            group.addTask {
                do {
                    let (_, response) = try await session.bytes(for: request)
                    return response is HTTPURLResponse
                } catch {
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    private func stopRunningEngine() {
        let wasRunning = handleBox?.handle != nil
        idleStopTask?.cancel()
        idleStopTask = nil
        handleBox?.stop()
        handleBox = nil
        if wasRunning {
            notifyRunningObservers(false)
        }
    }

    private func notifyRunningObservers(_ running: Bool) {
        for observer in runningObservers.values {
            observer(running)
        }
    }

    @discardableResult
    private func startIfNeeded() throws -> OpaquePointer {
        guard p2pTrafficAllowed else {
            throw TorrentEngineError.p2pTrafficDisallowed
        }
        lastUse = .now
        if let handle = handleBox?.handle {
            return handle
        }

        let encodedConfig: Data
        do {
            encodedConfig = try JSONEncoder().encode(config)
        } catch {
            throw TorrentEngineError.invalidConfiguration(error.localizedDescription)
        }
        let configJSON = String(decoding: encodedConfig, as: UTF8.self)

        var errorPointer: UnsafeMutablePointer<CChar>?
        let handle = configJSON.withCString { configPointer in
            vesper_engine_start(configPointer, &errorPointer)
        }
        if let errorPointer {
            let message = String(cString: errorPointer)
            vesper_string_free(errorPointer)
            throw TorrentEngineError.startFailed(message)
        }
        guard let handle else {
            throw TorrentEngineError.startFailed("The engine returned a null handle.")
        }
        handleBox = EngineHandleBox(handle: handle)
        lastUse = .now
        scheduleIdleStop()
        notifyRunningObservers(true)
        return handle
    }

    // MARK: - Torrent operations

    public func addMagnet(
        _ magnetURI: String,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus {
        let handle = try startIfNeeded()
        // Waiting for the torrent's details can take longer than the idle delay.
        defer { lastUse = .now }
        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer = magnetURI.withCString { magnetPointer -> UnsafeMutablePointer<CChar>? in
            if let outputDirectory {
                return outputDirectory.withCString { directoryPointer in
                    vesper_engine_add_magnet(
                        handle,
                        magnetPointer,
                        directoryPointer,
                        paused,
                        &errorPointer
                    )
                }
            }
            return vesper_engine_add_magnet(handle, magnetPointer, nil, paused, &errorPointer)
        }
        return try decodeStatus(resultPointer, errorPointer: &errorPointer, operation: "addMagnet")
    }

    public func addTorrentBytes(
        _ data: Data,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer: UnsafeMutablePointer<CChar>? = data.withUnsafeBytes { rawBuffer in
            let baseAddress = rawBuffer.bindMemory(to: UInt8.self).baseAddress
            if let outputDirectory {
                return outputDirectory.withCString { directoryPointer in
                    vesper_engine_add_torrent_bytes(
                        handle,
                        baseAddress,
                        data.count,
                        directoryPointer,
                        paused,
                        &errorPointer
                    )
                }
            }
            return vesper_engine_add_torrent_bytes(
                handle,
                baseAddress,
                data.count,
                nil,
                paused,
                &errorPointer
            )
        }
        return try decodeStatus(resultPointer, errorPointer: &errorPointer, operation: "addTorrentBytes")
    }

    public func streamURL(torrentID: Int, fileIndex: Int) async throws -> URL {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer = vesper_engine_stream_url(handle, torrentID, fileIndex, &errorPointer)
        let string = try decodeString(resultPointer, errorPointer: &errorPointer, operation: "streamURL")
        guard let url = URL(string: string) else {
            throw TorrentEngineError.invalidResponse("streamURL: \(string)")
        }
        return url
    }

    public func selectOnlyFile(torrentID: Int, fileIndex: Int) async throws {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let success = vesper_engine_select_only_file(handle, torrentID, fileIndex, &errorPointer)
        try checkBoolResult(success, errorPointer: &errorPointer, operation: "selectOnlyFile")
    }

    public func status(torrentID: Int) async throws -> TorrentStatus {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer = vesper_engine_status(handle, torrentID, &errorPointer)
        return try decodeStatus(resultPointer, errorPointer: &errorPointer, operation: "status")
    }

    public func list() async throws -> [TorrentStatus] {
        try listTorrents(startIfNeeded())
    }

    private func listTorrents(_ handle: OpaquePointer) throws -> [TorrentStatus] {
        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer = vesper_engine_list(handle, &errorPointer)
        let json = try decodeString(resultPointer, errorPointer: &errorPointer, operation: "list")
        do {
            let response = try JSONDecoder().decode(TorrentListResponse.self, from: Data(json.utf8))
            return response.torrents
        } catch {
            throw TorrentEngineError.invalidResponse("list: \(error.localizedDescription)")
        }
    }

    public func pause(torrentID: Int) async throws {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let success = vesper_engine_pause(handle, torrentID, &errorPointer)
        try checkBoolResult(success, errorPointer: &errorPointer, operation: "pause")
    }

    public func resume(torrentID: Int) async throws {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let success = vesper_engine_resume(handle, torrentID, &errorPointer)
        try checkBoolResult(success, errorPointer: &errorPointer, operation: "resume")
    }

    public func remove(torrentID: Int, deleteFiles: Bool) async throws {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let success = vesper_engine_remove(handle, torrentID, deleteFiles, &errorPointer)
        try checkBoolResult(success, errorPointer: &errorPointer, operation: "remove")
    }

    public func endStreamingSession(torrentID: Int) async throws {
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let success = vesper_engine_pause(handle, torrentID, &errorPointer)
        try checkBoolResult(success, errorPointer: &errorPointer, operation: "endStreamingSession")
    }

    public func cachedRanges(torrentID: Int, fileIndex: Int) async throws -> [ClosedRange<Double>] {
        guard p2pTrafficAllowed else { return [] }
        let handle = try startIfNeeded()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let resultPointer = vesper_engine_cached_ranges(handle, torrentID, fileIndex, &errorPointer)
        let json = try decodeString(resultPointer, errorPointer: &errorPointer, operation: "cachedRanges")
        do {
            let decoded = try JSONDecoder().decode([CachedRangeDTO].self, from: Data(json.utf8))
            return decoded.compactMap { range in
                guard range.start.isFinite, range.end.isFinite else { return nil }
                let lower = min(max(0, min(range.start, range.end)), 1)
                let upper = min(max(0, max(range.start, range.end)), 1)
                guard upper > lower else { return nil }
                return lower...upper
            }
        } catch {
            throw TorrentEngineError.invalidResponse("cachedRanges: \(error.localizedDescription)")
        }
    }

    // MARK: - Video file selection

    public nonisolated func selectPrimaryVideoFile(
        from files: [TorrentFile],
        preferredIndex: Int? = nil,
        preferredFileName: String? = nil
    ) -> Int? {
        TorrentFileSelector.selectPrimaryVideoFile(
            from: files,
            preferredIndex: preferredIndex,
            preferredFileName: preferredFileName
        )
    }

    // MARK: - FFI decoding helpers

    private func takeString(_ pointer: UnsafeMutablePointer<CChar>) -> String {
        let value = String(cString: pointer)
        vesper_string_free(pointer)
        return value
    }

    private func decodeString(
        _ resultPointer: UnsafeMutablePointer<CChar>?,
        errorPointer: inout UnsafeMutablePointer<CChar>?,
        operation: String
    ) throws -> String {
        if let pointer = errorPointer {
            let message = String(cString: pointer)
            vesper_string_free(pointer)
            errorPointer = nil
            throw TorrentEngineError.operationFailed("\(operation): \(message)")
        }
        guard let resultPointer else {
            throw TorrentEngineError.operationFailed("\(operation): empty response")
        }
        return takeString(resultPointer)
    }

    private func decodeStatus(
        _ resultPointer: UnsafeMutablePointer<CChar>?,
        errorPointer: inout UnsafeMutablePointer<CChar>?,
        operation: String
    ) throws -> TorrentStatus {
        let json = try decodeString(resultPointer, errorPointer: &errorPointer, operation: operation)
        do {
            return try JSONDecoder().decode(TorrentStatus.self, from: Data(json.utf8))
        } catch {
            throw TorrentEngineError.invalidResponse("\(operation): \(error.localizedDescription)")
        }
    }

    private func checkBoolResult(
        _ success: Bool,
        errorPointer: inout UnsafeMutablePointer<CChar>?,
        operation: String
    ) throws {
        if let pointer = errorPointer {
            let message = String(cString: pointer)
            vesper_string_free(pointer)
            errorPointer = nil
            throw TorrentEngineError.operationFailed("\(operation): \(message)")
        }
        guard success else {
            throw TorrentEngineError.operationFailed("\(operation): operation returned false")
        }
    }
}
