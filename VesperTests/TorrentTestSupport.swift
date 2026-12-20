import Foundation
import XCTest
@testable import Vesper

actor FakeTorrentEngine: TorrentEngineProtocol {
    struct AddedTorrent: Sendable, Equatable {
        var magnetURI: String
        var outputDirectory: String?
        var paused: Bool
        var torrentID: Int
    }

    struct Removal: Sendable, Equatable {
        var torrentID: Int
        var deleteFiles: Bool
    }

    struct StreamURLCall: Sendable, Equatable {
        var torrentID: Int
        var fileIndex: Int
    }

    private(set) var addedTorrents: [AddedTorrent] = []
    private(set) var removals: [Removal] = []
    private(set) var pausedTorrentIDs: [Int] = []
    private(set) var resumedTorrentIDs: [Int] = []
    private(set) var streamURLCalls: [StreamURLCall] = []
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var p2pAllowedCalls: [Bool] = []
    private(set) var healthCheckCalls = 0
    private(set) var running = false
    private var healthResults: [TorrentEngineHealth] = []
    private var runningObservers: [UUID: @Sendable (Bool) -> Void] = [:]

    var httpPortValue: UInt16 = 45_678
    var defaultFiles: [TorrentFile] = [
        TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 1_000_000_000)
    ]
    var defaultTotalBytes: Int64 = 1_000_000_000
    var progressOnAdd: Int64 = 0
    var finishedOnAdd = false
    var failAddMagnet: Error?
    /// When true, `endStreamingSession` pauses and keeps the torrent in the
    /// session (concrete engine behaviour); when false it removes it (legacy
    /// lightweight test-double behaviour used by older tests).
    private(set) var suspendPausesTorrent = false
    private(set) var resumePreservesInitializing = false

    private var nextID = 1
    private var statuses: [Int: TorrentStatus] = [:]

    func configure(
        files: [TorrentFile],
        totalBytes: Int64? = nil,
        progressBytes: Int64 = 0,
        finishedOnAdd: Bool = false
    ) {
        self.defaultFiles = files
        self.defaultTotalBytes = totalBytes ?? files.map(\.length).reduce(0, +)
        self.progressOnAdd = progressBytes
        self.finishedOnAdd = finishedOnAdd
    }

    func setAddFailure(_ error: Error?) {
        failAddMagnet = error
    }

    func setSuspendPausesTorrent(_ value: Bool) {
        suspendPausesTorrent = value
    }

    func setResumePreservesInitializing(_ value: Bool) {
        resumePreservesInitializing = value
    }

    /// Queues results for upcoming `ensureEngineHealthy()` calls; once drained
    /// the fake falls back to `.healthy` when running or `.notRunning`.
    func enqueueHealthResults(_ results: [TorrentEngineHealth]) {
        healthResults.append(contentsOf: results)
    }

    func ensureEngineHealthy() async -> TorrentEngineHealth {
        healthCheckCalls += 1
        if !healthResults.isEmpty {
            return healthResults.removeFirst()
        }
        return running ? .healthy : .notRunning
    }

    /// Simulates the engine coming back after a restart: every torrent gets a
    /// fresh ID and returns paused, like librqbit restoring its session.
    func simulateRestartPreservingTorrents() {
        var rebuilt: [Int: TorrentStatus] = [:]
        for old in statuses.values.sorted(by: { $0.id < $1.id }) {
            var copy = old
            let newID = nextID
            nextID += 1
            copy.id = newID
            if !copy.finished {
                copy.paused = true
                copy.state = "paused"
                copy.downloadSpeedBps = 0
                copy.uploadSpeedBps = 0
            }
            rebuilt[newID] = copy
        }
        statuses = rebuilt
        setRunning(true)
    }

    @discardableResult
    func simulateRestoredTorrent(
        infoHash: String,
        outputDirectory: String,
        files: [TorrentFile]? = nil,
        progressBytes: Int64 = 0,
        finished: Bool = false
    ) -> TorrentStatus {
        let id = nextID
        nextID += 1
        let resolvedFiles = files ?? defaultFiles
        let status = TorrentStatus(
            id: id,
            infoHash: infoHash.lowercased(),
            name: "Restored Torrent",
            state: "paused",
            paused: true,
            finished: finished,
            progressBytes: progressBytes,
            totalBytes: resolvedFiles.map(\.length).reduce(0, +),
            uploadedBytes: 0,
            downloadSpeedBps: 0,
            uploadSpeedBps: 0,
            livePeers: 0,
            seenPeers: 0,
            error: nil,
            outputFolder: outputDirectory,
            files: resolvedFiles
        )
        statuses[id] = status
        return status
    }

    func setStatus(_ status: TorrentStatus) {
        statuses[status.id] = status
    }

    func currentStatus(id: Int) -> TorrentStatus? {
        statuses[id]
    }

    func start() async throws -> UInt16 {
        startCount += 1
        setRunning(true)
        return httpPortValue
    }

    func httpPort() async throws -> UInt16 {
        httpPortValue
    }

    func setP2PTrafficAllowed(_ allowed: Bool) async {
        p2pAllowedCalls.append(allowed)
        if !allowed {
            await stop()
        }
    }

    func isRunning() async -> Bool {
        running
    }

    func observeRunningState(_ handler: @escaping @Sendable (Bool) -> Void) async {
        runningObservers[UUID()] = handler
        handler(running)
    }

    private func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        for observer in runningObservers.values {
            observer(value)
        }
    }

    func addMagnet(
        _ magnetURI: String,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus {
        if let failAddMagnet {
            throw failAddMagnet
        }
        let infoHash = StreamCacheManager.infoHash(fromMagnet: magnetURI) ?? "hash\(nextID)"
        if let existing = statuses.values.first(where: {
            $0.infoHash.lowercased() == infoHash.lowercased()
        }) {
            let requested = outputDirectory.map {
                URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path
            }
            let existingFolder = URL(
                fileURLWithPath: existing.outputFolder,
                isDirectory: true
            ).standardizedFileURL.path
            if let requested, !existing.outputFolder.isEmpty, requested != existingFolder {
                removals.append(Removal(torrentID: existing.id, deleteFiles: false))
                statuses.removeValue(forKey: existing.id)
            } else {
                return existing
            }
        }
        let id = nextID
        nextID += 1
        let status = TorrentStatus(
            id: id,
            infoHash: infoHash,
            name: "Fake Torrent",
            state: paused ? "paused" : "live",
            paused: paused,
            finished: finishedOnAdd,
            progressBytes: progressOnAdd,
            totalBytes: defaultTotalBytes,
            uploadedBytes: 0,
            downloadSpeedBps: 0,
            uploadSpeedBps: 0,
            livePeers: 0,
            seenPeers: 0,
            error: nil,
            outputFolder: outputDirectory ?? "",
            files: defaultFiles
        )
        statuses[id] = status
        addedTorrents.append(
            AddedTorrent(
                magnetURI: magnetURI,
                outputDirectory: outputDirectory,
                paused: paused,
                torrentID: id
            )
        )
        return status
    }

    func addTorrentBytes(
        _ data: Data,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus {
        try await addMagnet(
            "magnet:?xt=urn:btih:\(data.count)_\(nextID)",
            outputDirectory: outputDirectory,
            paused: paused
        )
    }

    func streamURL(torrentID: Int, fileIndex: Int) async throws -> URL {
        streamURLCalls.append(StreamURLCall(torrentID: torrentID, fileIndex: fileIndex))
        return URL(
            string: "http://127.0.0.1:\(httpPortValue)/torrents/\(torrentID)/stream/\(fileIndex)"
        )!
    }

    func status(torrentID: Int) async throws -> TorrentStatus {
        guard let status = statuses[torrentID] else {
            throw TorrentEngineError.operationFailed("torrent \(torrentID) not found")
        }
        return status
    }

    func list() async throws -> [TorrentStatus] {
        statuses.values.sorted { $0.id < $1.id }
    }

    func pause(torrentID: Int) async throws {
        guard var status = statuses[torrentID] else {
            throw TorrentEngineError.operationFailed("torrent \(torrentID) not found")
        }
        pausedTorrentIDs.append(torrentID)
        status.paused = true
        status.state = "paused"
        statuses[torrentID] = status
    }

    func resume(torrentID: Int) async throws {
        guard var status = statuses[torrentID] else {
            throw TorrentEngineError.operationFailed("torrent \(torrentID) not found")
        }
        resumedTorrentIDs.append(torrentID)
        if resumePreservesInitializing && status.state == "initializing" {
            statuses[torrentID] = status
            return
        }
        status.paused = false
        status.state = "live"
        statuses[torrentID] = status
    }

    func remove(torrentID: Int, deleteFiles: Bool) async throws {
        guard statuses[torrentID] != nil else {
            throw TorrentEngineError.operationFailed("torrent \(torrentID) not found")
        }
        removals.append(Removal(torrentID: torrentID, deleteFiles: deleteFiles))
        statuses.removeValue(forKey: torrentID)
    }

    func endStreamingSession(torrentID: Int) async throws {
        if suspendPausesTorrent {
            guard var status = statuses[torrentID] else {
                throw TorrentEngineError.operationFailed("torrent \(torrentID) not found")
            }
            if !status.paused {
                pausedTorrentIDs.append(torrentID)
                status.paused = true
                status.state = "paused"
                status.livePeers = 0
                status.downloadSpeedBps = 0
                status.uploadSpeedBps = 0
                statuses[torrentID] = status
            }
        } else {
            try await remove(torrentID: torrentID, deleteFiles: false)
        }
    }

    func stop() async {
        stopCount += 1
        statuses.removeAll()
        setRunning(false)
    }
}

enum TorrentTestSupport {
    static func makeTemporaryDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "Vesper-\(label)-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor
    static func makeProfileManager(baseDirectory: URL) async throws -> ProfileManager {
        let store = LocalStore(baseDirectory: baseDirectory)
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()
        return manager
    }

    static func torrentStream(
        id: String,
        infoHash: String,
        magnetURI: String? = nil,
        fileIndex: Int? = nil,
        fileName: String? = nil,
        quality: String? = "1080p",
        seeders: Int? = 20,
        sizeBytes: Int64? = nil
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: "Torrent \(quality ?? "SD")",
            source: .torrent(
                magnetURI: magnetURI ?? "magnet:?xt=urn:btih:\(infoHash)",
                infoHash: infoHash,
                fileIndex: fileIndex,
                fileName: fileName
            ),
            providerKind: .addon,
            providerID: "fake.addon",
            quality: quality,
            seeders: seeders,
            sizeBytes: sizeBytes
        )
    }
}

/// `XCTUnwrap` takes an autoclosure, which cannot contain `await`. Await the
/// value first and pass it here.
func requireValue<T>(
    _ value: T?,
    file: StaticString = #filePath,
    line: UInt = #line
) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
