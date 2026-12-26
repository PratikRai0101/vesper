import Foundation
import Observation

public enum DownloadManagerError: Error, LocalizedError, Equatable, Sendable {
    case downloadNotFound(String)
    case invalidStream
    case missingMagnetOrInfoHash
    case missingDirectSource(String)
    case torrentEngineFailure(String)
    case directDownloadFailed(Int)
    case directDownloadRejected(String)

    public var errorDescription: String? {
        switch self {
        case .downloadNotFound(let id):
            return "Download not found: \(id)"
        case .invalidStream:
            return "The Stream is not a torrent Stream."
        case .missingMagnetOrInfoHash:
            return "The Download does not include a magnet URI."
        case .missingDirectSource(let id):
            return "The Download source is missing. Tap Try again to look for the Stream again. (\(id))"
        case .torrentEngineFailure(let message):
            return "Torrent engine error: \(message)"
        case .directDownloadFailed(let status):
            return "Direct Download failed with HTTP status \(status)."
        case .directDownloadRejected(let message):
            return message
        }
    }
}

/// Live transfer metrics exposed for Download UI rows.
public struct DownloadLiveStats: Sendable, Equatable {
    public var downloadSpeedBps: Int64
    public var uploadSpeedBps: Int64
    public var livePeers: Int
    public var seenPeers: Int

    public init(
        downloadSpeedBps: Int64 = 0,
        uploadSpeedBps: Int64 = 0,
        livePeers: Int = 0,
        seenPeers: Int = 0
    ) {
        self.downloadSpeedBps = downloadSpeedBps
        self.uploadSpeedBps = uploadSpeedBps
        self.livePeers = livePeers
        self.seenPeers = seenPeers
    }
}

struct DirectSpeedSample {
    var bytes: Int64
    var time: Date
    var speed: Int64
}

struct DirectPendingProgress {
    var downloadedBytes: Int64
    var totalBytes: Int64?
    var speedBps: Int64
}

/// Manages persistent Downloads under `Application Support/Vesper/Downloads/`.
/// Supports P2P torrent Downloads with byte-reuse from the Stream Cache and
/// direct HTTP Downloads that continue from the last saved byte. Both kinds run
/// the silent audio keep-alive while they are active (ADR-0005).
@MainActor
@Observable
public final class DownloadManager {
    @ObservationIgnored public let downloadsDirectory: URL
    @ObservationIgnored let profileManager: ProfileManager
    @ObservationIgnored let torrentEngine: TorrentEngineProtocol
    @ObservationIgnored let streamCacheManager: StreamCacheManager?
    @ObservationIgnored let p2pGuard: P2PNetworkGuard?
    @ObservationIgnored let pollInterval: TimeInterval
    @ObservationIgnored let maxConcurrentDownloads: Int
    @ObservationIgnored let availableDiskSpace: () -> Int64?
    @ObservationIgnored let directProgressInterval: TimeInterval
    @ObservationIgnored let directPersistInterval: TimeInterval
    @ObservationIgnored let directRetryBaseDelay: TimeInterval
    @ObservationIgnored let directRestoreDrainDelay: TimeInterval
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored let directTransport: DirectDownloadTransport
    @ObservationIgnored let directStore: DirectDownloadStore
    public let backgroundKeepAlive: BackgroundDownloadKeepAlive

    @ObservationIgnored var torrentIDsByDownloadID: [String: Int] = [:]
    @ObservationIgnored var downloadIDsByTorrentID: [Int: String] = [:]
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var didLoadPersistentState = false
    @ObservationIgnored var didRestoreUnfinishedDownloads = false
    @ObservationIgnored var didMutateDownloads = false
    @ObservationIgnored var isRecoveringFromEngineRestart = false
    @ObservationIgnored private var appIsActive = true
    @ObservationIgnored var startingDownloadIDs: Set<String> = []
    @ObservationIgnored var enqueuingIDs: Set<String> = []
    @ObservationIgnored var directSources: [String: DirectDownloadSource] = [:]
    @ObservationIgnored var directSourcesUnreadable = false
    @ObservationIgnored var directActiveIDs: Set<String> = []
    @ObservationIgnored var directCurrentTaskIDs: [String: Int] = [:]
    @ObservationIgnored var directResolvedAttempts: Set<String> = []
    @ObservationIgnored var directRestartedFresh: Set<String> = []
    @ObservationIgnored var directSpaceCheckedTotals: [String: Int64] = [:]
    @ObservationIgnored var directSpeedSamples: [String: DirectSpeedSample] = [:]
    @ObservationIgnored var directPendingProgress: [String: DirectPendingProgress] = [:]
    @ObservationIgnored var directLastPublished: [String: Date] = [:]
    @ObservationIgnored var directLastPersisted: [String: Date] = [:]
    @ObservationIgnored var directPublishTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var directPersistTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var directRetryTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var directRetryAttempts: [String: Int] = [:]
    @ObservationIgnored var directRetryBaselineBytes: [String: Int64] = [:]
    @ObservationIgnored var directResolutionTokens: [String: UUID] = [:]
    @ObservationIgnored var directResolutionTasks: [String: Task<Void, Never>] = [:]

    /// Filled by `AppContainer` so an expired or missing direct source can be
    /// looked for again with the existing Stream search.
    @ObservationIgnored var streamResolver: (@MainActor (DownloadItem, DirectDownloadSource?) async -> DirectDownloadSource?)?
    /// Invoked when an engine health check restarted a dead engine, so the
    /// owner can repair cross-service state (stream cache, player).
    @ObservationIgnored var onEngineRestart: (@MainActor () async -> Void)?

    public internal(set) var downloads: [DownloadItem] = []
    public internal(set) var liveTransferStats: [String: DownloadLiveStats] = [:]

    public var downloadSpeeds: [String: Int64] {
        liveTransferStats.mapValues(\.downloadSpeedBps)
    }

    public var peerCounts: [String: Int] {
        liveTransferStats.mapValues(\.livePeers)
    }

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    public init(
        profileManager: ProfileManager,
        torrentEngine: TorrentEngineProtocol,
        streamCacheManager: StreamCacheManager? = nil,
        backgroundKeepAlive: BackgroundDownloadKeepAlive? = nil,
        p2pGuard: P2PNetworkGuard? = nil,
        directTransport: DirectDownloadTransport? = nil,
        downloadsDirectory: URL? = nil,
        pollInterval: TimeInterval = 0.5,
        maxConcurrentDownloads: Int = 3,
        availableDiskSpace: (() -> Int64?)? = nil,
        directProgressInterval: TimeInterval = 0.5,
        directPersistInterval: TimeInterval = 3.0,
        directRetryBaseDelay: TimeInterval = 1.0,
        directRestoreDrainDelay: TimeInterval = 0.4,
        now: @escaping () -> Date = Date.init
    ) {
        self.profileManager = profileManager
        self.torrentEngine = torrentEngine
        self.streamCacheManager = streamCacheManager
        self.backgroundKeepAlive = backgroundKeepAlive ?? BackgroundDownloadKeepAlive()
        self.p2pGuard = p2pGuard
        let resolvedDirectory = downloadsDirectory
            ?? LocalStore.defaultBaseDirectory().appendingPathComponent("Downloads", isDirectory: true)
        self.downloadsDirectory = resolvedDirectory
        self.directStore = DirectDownloadStore(downloadsDirectory: resolvedDirectory)
        self.directTransport = directTransport ?? ResumableDirectDownloadTransport.shared
        self.pollInterval = max(0.01, pollInterval)
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.availableDiskSpace = availableDiskSpace ?? {
            DirectDownloadRules.availableDiskBytes(at: resolvedDirectory)
        }
        self.directProgressInterval = max(0.01, directProgressInterval)
        self.directPersistInterval = max(0.05, directPersistInterval)
        self.directRetryBaseDelay = max(0.001, directRetryBaseDelay)
        self.directRestoreDrainDelay = max(0, directRestoreDrainDelay)
        self.now = now
        if profileManager.isBootstrapped {
            self.downloads = profileManager.downloads
            self.didLoadPersistentState = true
        }
        switch self.directStore.loadSources() {
        case .missing:
            self.directSources = [:]
        case .loaded(let sources):
            self.directSources = sources
        case .unreadable:
            self.directSources = [:]
            self.directSourcesUnreadable = true
        }
        if self.directSources.isEmpty == false {
            self.registerDestinations(for: self.directSources)
        }
        let downloadsDirectoryForResolver = resolvedDirectory
        self.directTransport.setDestinationResolver { itemID in
            DownloadManager.fallbackDestination(
                itemID: itemID,
                downloadsDirectory: downloadsDirectoryForResolver
            )
        }
        self.directTransport.eventHandler = { [weak self] event in
            await self?.handleDirectEvent(event)
        }
        self.backgroundKeepAlive.onActiveChange = { [weak self] in
            self?.updateSuspensionRisk()
        }
        refreshKeepAlive()
    }

    // MARK: - Enqueueing

    @discardableResult
    public func enqueueTorrentDownload(
        stream: Stream,
        titleID: String,
        episodeID: String? = nil,
        displayName: String
    ) async throws -> DownloadItem {
        guard case .torrent(let magnetURI, let infoHash, let fileIndex, let fileName) = stream.source else {
            throw DownloadManagerError.invalidStream
        }
        return try await enqueueTorrentDownload(
            magnetURI: magnetURI,
            infoHash: infoHash,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            fileIndex: fileIndex,
            fileName: fileName
        )
    }

    @discardableResult
    public func enqueueTorrentDownload(
        magnetURI: String,
        infoHash: String? = nil,
        titleID: String,
        episodeID: String? = nil,
        displayName: String,
        fileIndex: Int? = nil,
        fileName: String? = nil
    ) async throws -> DownloadItem {
        await ensureLoaded()
        didMutateDownloads = true

        let itemID = "\(titleID):\(episodeID ?? displayName)"
        let resolvedHash = StreamCacheManager.normalizedInfoHash(infoHash)
            ?? StreamCacheManager.infoHash(fromMagnet: magnetURI)
            ?? "unknown-\(UUID().uuidString.lowercased())"
        if let existing = downloads.first(where: { $0.id == itemID }) {
            if existing.state == .completed {
                return existing
            }
            if existing.magnetURI == nil {
                // Choosing a torrent instead of an unfinished direct Download:
                // stop the direct transfer and drop its partial files.
                await clearDirectTransferState(for: itemID, cancelTransport: true)
                removeDirectSource(for: itemID)
                wipeDownloadDirectory(forID: itemID)
                liveTransferStats.removeValue(forKey: itemID)
            } else if existing.state == .downloading || existing.state == .queued {
                return existing
            } else {
                let sameTorrent = StreamCacheManager.normalizedInfoHash(existing.infoHash) == resolvedHash
                    && (fileIndex == nil || existing.fileIndex == fileIndex)
                if sameTorrent {
                    try await resume(id: itemID)
                    let latest = downloads.first(where: { $0.id == itemID }) ?? existing
                    if latest.state == .failed {
                        throw DownloadManagerError.torrentEngineFailure(
                            latest.errorMessage ?? "Torrent engine error."
                        )
                    }
                    return latest
                }
                await removeTorrentForReplacement(item: existing)
                wipeDownloadDirectory(forID: itemID)
            }
        }

        let outputDirectory = downloadDirectory(forID: itemID)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        // Byte-reuse promotion: move buffered Stream Cache bytes into the
        // persistent Download directory before re-adding the torrent.
        if let cacheManager = streamCacheManager,
           let cachedDirectory = try? await cacheManager.extractCachedDirectoryForDownload(infoHash: resolvedHash) {
            try promoteCachedBytes(from: cachedDirectory, into: outputDirectory)
        }

        let baseMagnet = magnetURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "magnet:?xt=urn:btih:\(resolvedHash)"
            : magnetURI
        let resolvedMagnet = TorrentMagnet.addingDefaultTrackersIfNeeded(to: baseMagnet)
        let item = DownloadItem(
            id: itemID,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            infoHash: resolvedHash,
            magnetURI: resolvedMagnet,
            fileIndex: fileIndex,
            outputPath: outputDirectory.path,
            totalBytes: 0,
            downloadedBytes: 0,
            state: .queued,
            createdAt: now()
        )
        enqueuingIDs.insert(itemID)
        do {
            try await persist(item)
        } catch {
            enqueuingIDs.remove(itemID)
            throw error
        }
        enqueuingIDs.remove(itemID)
        await scheduleQueue()
        let latest = downloads.first(where: { $0.id == itemID }) ?? item
        if latest.state == .failed {
            throw DownloadManagerError.torrentEngineFailure(
                latest.errorMessage ?? "Torrent engine error."
            )
        }
        return latest
    }

    // MARK: - Queue

    /// Starts queued Downloads in order while at most
    /// `maxConcurrentDownloads` are active. P2P-blocked torrents stay queued
    /// with a reason and never touch the engine.
    func scheduleQueue() async {
        guard didLoadPersistentState else { return }
        while true {
            let activeCount = downloads.filter { $0.state == .downloading }.count
                + startingDownloadIDs.count
            guard activeCount < maxConcurrentDownloads else { break }
            let queued = downloads
                .filter {
                    $0.state == .queued
                        && !startingDownloadIDs.contains($0.id)
                        && !enqueuingIDs.contains($0.id)
                }
                .sorted { lhs, rhs in
                    if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                    return lhs.id < rhs.id
                }
            var startedOne = false
            for candidate in queued {
                let activeNow = downloads.filter { $0.state == .downloading }.count
                    + startingDownloadIDs.count
                if activeNow >= maxConcurrentDownloads { break }
                if candidate.magnetURI != nil {
                    if let reason = p2pBlockReason() {
                        await setWaitingReason(reason, for: candidate.id)
                        continue
                    }
                }
                startingDownloadIDs.insert(candidate.id)
                if candidate.magnetURI != nil {
                    await startTorrentItem(candidate)
                } else {
                    await startDirectItem(candidate)
                }
                startingDownloadIDs.remove(candidate.id)
                startedOne = true
                break
            }
            if !startedOne { break }
        }
        updatePolling()
        refreshKeepAlive()
    }

    private func setWaitingReason(_ reason: String, for id: String) async {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].state == .queued,
              downloads[index].waitingReason != reason else { return }
        downloads[index].waitingReason = reason
        try? await profileManager.upsertDownload(downloads[index])
    }

    func p2pBlockReason() -> String? {
        guard let p2pGuard else { return nil }
        switch p2pGuard.decision(settings: profileManager.settings) {
        case .allowed:
            return nil
        case .blocked(.vpnRequired):
            return "Waiting for a VPN connection. P2P is set to VPN only in Settings."
        case .blocked(.wifiRequired):
            return "Waiting for Wi-Fi. P2P is set to Wi-Fi only in Settings."
        }
    }

    // MARK: - Torrent start

    private func startTorrentItem(_ candidate: DownloadItem) async {
        let id = candidate.id
        guard let current = downloads.first(where: { $0.id == id }),
              current.state == .queued else { return }
        if let reason = p2pBlockReason() {
            await setWaitingReason(reason, for: id)
            return
        }
        await ensureEngineHealthyForTorrentStart()
        guard let refreshed = downloads.first(where: { $0.id == id }) else { return }
        if let reason = p2pBlockReason() {
            await setWaitingReason(reason, for: id)
            return
        }
        if refreshed.state == .downloading || refreshed.state == .completed { return }
        var item = refreshed
        guard let magnet = item.magnetURI, !magnet.isEmpty else {
            await markTorrentDownloadFailed(
                itemID: id,
                error: DownloadManagerError.missingMagnetOrInfoHash
            )
            return
        }
        let directory = downloadDirectory(forID: id)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var status: TorrentStatus?

            if let torrentID = torrentIDsByDownloadID[id] {
                if let reason = p2pBlockReason() {
                    await setWaitingReason(reason, for: id)
                    return
                }
                do {
                    try await torrentEngine.resume(torrentID: torrentID)
                    status = try await torrentEngine.status(torrentID: torrentID)
                } catch {
                    torrentIDsByDownloadID.removeValue(forKey: id)
                    downloadIDsByTorrentID.removeValue(forKey: torrentID)
                }
            }

            if status == nil,
               let hash = StreamCacheManager.normalizedInfoHash(item.infoHash) {
                if let reason = p2pBlockReason() {
                    await setWaitingReason(reason, for: id)
                    return
                }
                if let managed = try? await torrentEngine.list(),
                   let existing = managed.first(where: {
                       $0.infoHash.lowercased() == hash
                           && matchesDownloadFolder($0.outputFolder, item: item, id: id)
                   }) {
                    var matched = existing
                    if matched.paused && !matched.finished {
                        if let reason = p2pBlockReason() {
                            await setWaitingReason(reason, for: id)
                            return
                        }
                        try await torrentEngine.resume(torrentID: matched.id)
                        matched = try await torrentEngine.status(torrentID: matched.id)
                    }
                    torrentIDsByDownloadID[id] = matched.id
                    downloadIDsByTorrentID[matched.id] = id
                    status = matched
                }
            }

            if status == nil {
                if let reason = p2pBlockReason() {
                    await setWaitingReason(reason, for: id)
                    return
                }
                let resolvedMagnet = TorrentMagnet.addingDefaultTrackersIfNeeded(to: magnet)
                var added = try await torrentEngine.addMagnet(
                    resolvedMagnet,
                    outputDirectory: directory.path,
                    paused: false
                )
                if added.paused && !added.finished {
                    try await torrentEngine.resume(torrentID: added.id)
                    added = try await torrentEngine.status(torrentID: added.id)
                }
                guard sameDirectory(added.outputFolder, directory) else {
                    if !added.outputFolder.isEmpty {
                        try? await torrentEngine.remove(torrentID: added.id, deleteFiles: false)
                    }
                    throw DownloadManagerError.torrentEngineFailure(
                        "Torrent opened in unexpected folder: \(added.outputFolder)"
                    )
                }
                torrentIDsByDownloadID[id] = added.id
                downloadIDsByTorrentID[added.id] = id
                status = added
            }

            guard let resolved = status else {
                throw DownloadManagerError.torrentEngineFailure("The torrent engine returned no status.")
            }
            if resolved.infoHash.isEmpty == false,
               item.infoHash == nil || item.infoHash?.hasPrefix("unknown-") == true {
                item.infoHash = resolved.infoHash.lowercased()
            }
            let preferredName: String? = {
                let stored = item.outputPath
                guard !stored.isEmpty, stored != directory.path else { return nil }
                return URL(fileURLWithPath: stored).lastPathComponent
            }()
            if let selectedIndex = TorrentFileSelector.selectPrimaryVideoFile(
                from: resolved.files,
                preferredIndex: item.fileIndex,
                preferredFileName: preferredName
            ) ?? item.fileIndex {
                item.fileIndex = selectedIndex
            }
            if let file = resolved.files.first(where: { $0.index == item.fileIndex ?? -1 }) {
                item.outputPath = fileURL(in: directory, relativePath: file.name).path
                item.totalBytes = max(item.totalBytes, file.length)
            } else if resolved.totalBytes > 0 {
                item.totalBytes = max(item.totalBytes, resolved.totalBytes)
            }

            item.errorMessage = nil
            item.waitingReason = nil
            if resolved.finished {
                if let index = downloads.firstIndex(where: { $0.id == id }) {
                    downloads[index] = item
                }
                await finishTorrentDownload(itemID: id, status: resolved)
                return
            }
            item.state = effectiveState(for: resolved)
            item.downloadedBytes = resolved.progressBytes
            if let index = downloads.firstIndex(where: { $0.id == id }) {
                downloads[index] = item
            }
            if item.state == .downloading {
                liveTransferStats[id] = DownloadLiveStats(
                    downloadSpeedBps: resolved.downloadSpeedBps,
                    uploadSpeedBps: resolved.uploadSpeedBps,
                    livePeers: resolved.livePeers,
                    seenPeers: resolved.seenPeers
                )
            } else {
                liveTransferStats.removeValue(forKey: id)
            }
            try? await profileManager.upsertDownload(item)
            updatePolling()
        } catch {
            await markTorrentDownloadFailed(
                itemID: id,
                error: DownloadManagerError.torrentEngineFailure(error.localizedDescription)
            )
        }
    }

    // MARK: - Controls

    public func pause(id: String) async throws {
        await ensureLoaded()
        didMutateDownloads = true
        guard let existing = downloads.first(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        guard existing.state != .completed else { return }

        if existing.magnetURI != nil {
            if existing.state == .paused { return }
            if existing.state == .queued || existing.state == .failed {
                guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
                var item = downloads[index]
                item.state = .paused
                item.waitingReason = nil
                downloads[index] = item
                try await persist(item)
                await scheduleQueue()
                return
            }
            let initial = existing
            if let torrentID = torrentIDsByDownloadID[id] {
                do {
                    try await torrentEngine.pause(torrentID: torrentID)
                } catch {
                    throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
                }
            } else if let hash = StreamCacheManager.normalizedInfoHash(initial.infoHash),
                      let managed = try? await torrentEngine.list(),
                      let found = managed.first(where: {
                          $0.infoHash.lowercased() == hash
                              && matchesDownloadFolder($0.outputFolder, item: initial, id: id)
                      }) {
                do {
                    try await torrentEngine.pause(torrentID: found.id)
                } catch {
                    throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
                }
                torrentIDsByDownloadID[id] = found.id
                downloadIDsByTorrentID[found.id] = id
            }
            guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
            var item = downloads[index]
            guard item.state != .completed, item.state != .paused else { return }
            item.state = .paused
            item.waitingReason = nil
            downloads[index] = item
            liveTransferStats.removeValue(forKey: id)
            try await persist(item)
            await scheduleQueue()
            updatePolling()
            refreshKeepAlive()
        } else {
            try await pauseDirect(id: id)
            await scheduleQueue()
        }
    }

    public func resume(id: String) async throws {
        await ensureLoaded()
        didMutateDownloads = true
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        var item = downloads[index]
        guard item.state != .completed else { return }

        if item.magnetURI != nil {
            enqueuingIDs.insert(id)
            if let reason = p2pBlockReason() {
                item.state = .queued
                item.waitingReason = reason
                item.errorMessage = nil
                downloads[index] = item
                try await persist(item)
                enqueuingIDs.remove(id)
                await scheduleQueue()
                updatePolling()
                refreshKeepAlive()
                return
            }
            item.state = .queued
            item.errorMessage = nil
            item.waitingReason = nil
            item.completedAt = nil
            downloads[index] = item
            try await persist(item)
            enqueuingIDs.remove(id)
            await scheduleQueue()
            updatePolling()
            refreshKeepAlive()
        } else {
            enqueuingIDs.insert(id)
            try await resumeDirect(id: id)
            enqueuingIDs.remove(id)
            await scheduleQueue()
        }
    }

    public func delete(id: String) async throws {
        await ensureLoaded()
        didMutateDownloads = true
        guard let item = downloads.first(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }

        if item.magnetURI != nil {
            if let torrentID = torrentIDsByDownloadID[id] {
                try? await torrentEngine.remove(torrentID: torrentID, deleteFiles: true)
                torrentIDsByDownloadID.removeValue(forKey: id)
                downloadIDsByTorrentID.removeValue(forKey: torrentID)
            } else if let hash = StreamCacheManager.normalizedInfoHash(item.infoHash),
                      let managed = try? await torrentEngine.list() {
                for existing in managed where
                    existing.infoHash.lowercased() == hash
                    && matchesDownloadFolder(existing.outputFolder, item: item, id: id) {
                    try? await torrentEngine.remove(torrentID: existing.id, deleteFiles: true)
                }
            }
        } else {
            await cancelDirectDownload(id: id)
        }

        let directory = downloadDirectory(forID: id)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: directory.path) {
            try? fileManager.removeItem(at: directory)
        }
        if item.magnetURI == nil, fileManager.fileExists(atPath: item.outputPath) {
            try? fileManager.removeItem(atPath: item.outputPath)
        }

        liveTransferStats.removeValue(forKey: id)
        downloads.removeAll { $0.id == id }
        try await profileManager.removeDownload(id: id)
        await scheduleQueue()
        updatePolling()
        refreshKeepAlive()
    }

    // MARK: - Engine restart recovery

    /// Probes a running engine before starting or resuming a torrent.
    private func ensureEngineHealthyForTorrentStart() async {
        guard !isRecoveringFromEngineRestart else { return }
        let health = await torrentEngine.ensureEngineHealthy()
        guard health == .restarted else { return }
        if let onEngineRestart {
            await onEngineRestart()
        } else {
            await recoverAfterEngineRestart()
        }
    }

    /// The engine is about to stop because nothing uses it, and its torrents
    /// come back under new IDs. An old ID could then name another torrent.
    public func forgetTorrentIDs() {
        torrentIDsByDownloadID.removeAll()
        downloadIDsByTorrentID.removeAll()
    }

    /// Rebuilds torrent-ID mappings after the engine restarted and resumes
    /// torrent Downloads that were `.downloading`. Restored torrents come back
    /// paused under new IDs, so stale IDs are discarded instead of trusted.
    public func recoverAfterEngineRestart() async {
        guard !isRecoveringFromEngineRestart else { return }
        isRecoveringFromEngineRestart = true
        defer { isRecoveringFromEngineRestart = false }
        await ensureLoaded()
        torrentIDsByDownloadID.removeAll()
        downloadIDsByTorrentID.removeAll()
        let blockedReason = p2pBlockReason()
        let downloadingIDs = downloads
            .filter { $0.state == .downloading && $0.magnetURI != nil }
            .map(\.id)
        for id in downloadingIDs {
            guard let index = downloads.firstIndex(where: { $0.id == id }),
                  downloads[index].state == .downloading,
                  downloads[index].magnetURI != nil else { continue }
            var updated = downloads[index]
            updated.state = .queued
            updated.waitingReason = blockedReason
            downloads[index] = updated
            liveTransferStats.removeValue(forKey: id)
            try? await profileManager.upsertDownload(updated)
        }
        await scheduleQueue()
        updatePolling()
        refreshKeepAlive()
    }

    func markTorrentDownloadFailed(itemID id: String, error: Error) async {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].state != .completed else {
            return
        }
        var updated = downloads[index]
        updated.state = .failed
        updated.errorMessage = error.localizedDescription
        updated.waitingReason = nil
        downloads[index] = updated
        liveTransferStats.removeValue(forKey: id)
        if let torrentID = torrentIDsByDownloadID.removeValue(forKey: id) {
            downloadIDsByTorrentID.removeValue(forKey: torrentID)
        }
        try? await profileManager.upsertDownload(updated)
    }

    // MARK: - Polling and status application

    /// Restores unfinished Downloads after launch, syncs active direct
    /// transfers, and polls active torrents. Safe to call repeatedly.
    public func refresh() async {
        await ensureLoaded()
        if !didRestoreUnfinishedDownloads {
            if didMutateDownloads {
                didRestoreUnfinishedDownloads = true
            } else {
                await restoreUnfinishedOnLaunch()
            }
        }
        await syncActiveDirectProgress()
        if let reason = p2pBlockReason() {
            await suspendActiveTorrentsForP2P(reason: reason)
            updatePolling()
            refreshKeepAlive()
            return
        }
        let activeItems = downloads.filter {
            $0.state == .downloading && torrentIDsByDownloadID[$0.id] != nil
        }
        for item in activeItems {
            guard let torrentID = torrentIDsByDownloadID[item.id] else { continue }
            do {
                let status = try await torrentEngine.status(torrentID: torrentID)
                await apply(status: status, toItemID: item.id)
            } catch {
                await recoverAfterEngineRestart()
                return
            }
        }
        await scheduleQueue()
        updatePolling()
        refreshKeepAlive()
    }

    private func suspendActiveTorrentsForP2P(reason: String) async {
        let activeIDs = downloads
            .filter { $0.magnetURI != nil && $0.state == .downloading }
            .map(\.id)
        var changed = false
        for id in activeIDs {
            guard let index = downloads.firstIndex(where: { $0.id == id }),
                  downloads[index].magnetURI != nil,
                  downloads[index].state == .downloading else { continue }
            var updated = downloads[index]
            updated.state = .queued
            updated.waitingReason = reason
            downloads[index] = updated
            liveTransferStats.removeValue(forKey: id)
            if let torrentID = torrentIDsByDownloadID.removeValue(forKey: id) {
                downloadIDsByTorrentID.removeValue(forKey: torrentID)
            }
            try? await profileManager.upsertDownload(updated)
            changed = true
        }
        if changed { await scheduleQueue() }
    }

    private func apply(status: TorrentStatus, toItemID id: String) async {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].state == .downloading,
              torrentIDsByDownloadID[id] == status.id else { return }
        var item = downloads[index]

        if let error = status.error, !status.finished {
            item.state = .failed
            item.errorMessage = error
            item.waitingReason = nil
            downloads[index] = item
            liveTransferStats.removeValue(forKey: id)
            if let torrentID = torrentIDsByDownloadID.removeValue(forKey: id) {
                downloadIDsByTorrentID.removeValue(forKey: torrentID)
            }
            try? await persist(item)
            return
        }

        // Finishing removes the torrent from the session, which would cut off a
        // player reading from it. Polling completes the Download afterwards.
        let isPlaying = torrentIDsByDownloadID[id].map {
            streamCacheManager?.isPlayingDownload(torrentID: $0) == true
        } ?? false
        if status.finished, !isPlaying {
            await finishTorrentDownload(itemID: id, status: status)
            return
        }

        if status.files.isEmpty == false,
           !status.files.contains(where: { $0.index == item.fileIndex ?? -1 }),
           let selectedIndex = TorrentFileSelector.selectPrimaryVideoFile(from: status.files) {
            item.fileIndex = selectedIndex
        }
        if let file = status.files.first(where: { $0.index == item.fileIndex ?? -1 }),
           item.fileIndex != nil {
            item.outputPath = fileURL(
                in: downloadDirectory(forID: id),
                relativePath: file.name
            ).path
            item.totalBytes = max(item.totalBytes, file.length)
        } else if status.totalBytes > 0 {
            item.totalBytes = max(item.totalBytes, status.totalBytes)
        }

        item.downloadedBytes = status.progressBytes
        item.state = isEffectivelyPaused(status) ? .paused : .downloading
        item.errorMessage = nil
        item.waitingReason = nil
        downloads[index] = item
        liveTransferStats[id] = DownloadLiveStats(
            downloadSpeedBps: status.downloadSpeedBps,
            uploadSpeedBps: status.uploadSpeedBps,
            livePeers: status.livePeers,
            seenPeers: status.seenPeers
        )
        try? await profileManager.upsertDownload(item)
    }

    private func finishTorrentDownload(itemID id: String, status: TorrentStatus) async {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        var item = downloads[index]
        let directory = downloadDirectory(forID: id)

        let resolvedFile: TorrentFile?
        if let currentFile = status.files.first(where: { $0.index == item.fileIndex ?? -1 }) {
            resolvedFile = currentFile
        } else if let selectedIndex = TorrentFileSelector.selectPrimaryVideoFile(from: status.files) {
            resolvedFile = status.files.first(where: { $0.index == selectedIndex })
        } else {
            resolvedFile = nil
        }
        if let resolvedFile {
            item.fileIndex = resolvedFile.index
            item.outputPath = fileURL(in: directory, relativePath: resolvedFile.name).path
            item.totalBytes = max(item.totalBytes, resolvedFile.length)
        }

        let total = max(item.totalBytes, status.totalBytes)
        if total > 0 {
            item.totalBytes = total
        }
        item.downloadedBytes = item.totalBytes > 0
            ? item.totalBytes
            : max(item.downloadedBytes, status.progressBytes)
        item.state = .completed
        item.completedAt = now()
        item.errorMessage = nil
        item.waitingReason = nil
        // Stop seeding immediately: remove from librqbit without deleting the
        // completed files on disk, then persist to ProfileManager before
        // publishing `.completed` so a completed item is already durable and no
        // observer can see it while seeding, live stats, or keep-alive remain.
        if let torrentID = torrentIDsByDownloadID[id] {
            try? await torrentEngine.remove(torrentID: torrentID, deleteFiles: false)
            torrentIDsByDownloadID.removeValue(forKey: id)
            downloadIDsByTorrentID.removeValue(forKey: torrentID)
        }
        try? await profileManager.upsertDownload(item)
        if let latestIndex = downloads.firstIndex(where: { $0.id == id }) {
            downloads[latestIndex] = item
        }
        liveTransferStats.removeValue(forKey: id)
        updatePolling()
        await scheduleQueue()
        refreshKeepAlive()
    }

    func updatePolling() {
        if needsTorrentPolling() {
            guard pollTask == nil else { return }
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    if !self.needsTorrentPolling() { break }
                    let interval = self.pollInterval
                    await self.refresh()
                    if !self.needsTorrentPolling() { break }
                    let nanoseconds = UInt64(max(0.005, interval) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                }
                self?.pollTask = nil
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func needsTorrentPolling() -> Bool {
        downloads.contains { item in
            item.state == .downloading && torrentIDsByDownloadID[item.id] != nil
        }
    }

    // MARK: - Offline playback lookup

    public func localPlaybackURL(titleID: String, episodeID: String? = nil) -> URL? {
        let matches = downloads
            .filter { $0.titleID == titleID && $0.episodeID == episodeID && $0.state == .completed }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
        for item in matches {
            if let url = resolvedPlaybackURL(for: item) {
                return url
            }
        }
        return nil
    }

    /// Completed Downloads exposed as local playable Stream candidates for the
    /// StreamAggregator.
    public func localStreams(for titleID: String, episodeID: String? = nil) -> [Stream] {
        let matches = downloads
            .filter { $0.titleID == titleID && $0.episodeID == episodeID && $0.state == .completed }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
        return matches.compactMap { item -> Stream? in
            guard let url = resolvedPlaybackURL(for: item) else { return nil }
            let metadata = StreamMetadataParser.parse(item.displayName)
            return Stream(
                id: "download:\(item.id)",
                title: item.displayName,
                source: .direct(url: url),
                providerKind: nil,
                providerID: "download:\(item.id)",
                quality: metadata.quality,
                seeders: nil,
                sizeBytes: item.totalBytes > 0 ? item.totalBytes : nil,
                hdrFormat: metadata.hdrFormat,
                codec: metadata.codec,
                audioFormat: metadata.audioFormat
            )
        }
    }

    private func resolvedPlaybackURL(for item: DownloadItem) -> URL? {
        let fileManager = FileManager.default
        let path = item.outputPath
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue {
                return URL(fileURLWithPath: path)
            }
            if let video = findVideoFile(in: URL(fileURLWithPath: path, isDirectory: true)) {
                return video
            }
        }
        let directory = downloadDirectory(forID: item.id)
        var directoryFlag: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &directoryFlag),
           directoryFlag.boolValue {
            return findVideoFile(in: directory)
        }
        return nil
    }

    private func findVideoFile(in directory: URL) -> URL? {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var candidates: [(url: URL, size: Int64, isSpecial: Bool)] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  TorrentFileSelector.isVideoFile(fileURL.lastPathComponent) else {
                continue
            }
            candidates.append((
                fileURL,
                Int64(values.fileSize ?? 0),
                TorrentFileSelector.isSampleOrTrailer(fileURL.lastPathComponent)
            ))
        }
        guard !candidates.isEmpty else { return nil }
        let nonSpecial = candidates.filter { !$0.isSpecial }
        let pool = nonSpecial.isEmpty ? candidates : nonSpecial
        return pool.max { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size < rhs.size }
            return lhs.url.path > rhs.url.path
        }?.url
    }

    // MARK: - Status and path helpers

    func isEffectivelyPaused(_ status: TorrentStatus) -> Bool {
        status.paused && status.state != "initializing"
    }

    private func effectiveState(for status: TorrentStatus) -> DownloadState {
        if status.finished { return .completed }
        if isEffectivelyPaused(status) { return .paused }
        return .downloading
    }

    private static func normalizedPath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return URL(fileURLWithPath: path, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    private func sameDirectory(_ path: String, _ directory: URL) -> Bool {
        guard !path.isEmpty else { return false }
        return Self.normalizedPath(path) == Self.normalizedPath(directory.path)
    }

    func matchesDownloadFolder(
        _ path: String,
        item: DownloadItem,
        id: String
    ) -> Bool {
        if sameDirectory(path, downloadDirectory(forID: id)) {
            return true
        }
        guard !item.outputPath.isEmpty else { return false }
        let storedDirectory = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent()
        return sameDirectory(path, storedDirectory)
    }

    // MARK: - Persistence and paths

    func ensureLoaded() async {
        if !profileManager.isBootstrapped {
            try? await profileManager.bootstrap()
        }
        if !didLoadPersistentState {
            downloads = profileManager.downloads
            didLoadPersistentState = true
        }
    }

    func persist(_ item: DownloadItem) async throws {
        if let index = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads[index] = item
        } else {
            downloads.append(item)
        }
        try await profileManager.upsertDownload(item)
    }

    func refreshKeepAlive() {
        backgroundKeepAlive.hasActiveDownloads = downloads.contains { item in
            if item.state == .downloading { return true }
            return item.state == .queued && item.waitingReason == nil
        }
    }

    /// Follows the app in and out of the foreground. Leaving without the
    /// keep-alive means iPadOS will soon suspend Vesper, so direct Downloads
    /// are handed to the system before that happens.
    func appActivityChanged(isActive: Bool) {
        appIsActive = isActive
        if isActive { backgroundKeepAlive.recoverFromInterruption() }
        updateSuspensionRisk()
    }

    private func updateSuspensionRisk() {
        directTransport.setMayBeSuspended(!appIsActive && !backgroundKeepAlive.isActive)
    }

    private func promoteCachedBytes(from cacheDirectory: URL, into outputDirectory: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: cacheDirectory.path) else { return }
        let children = try fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil
        )
        for child in children {
            let destination = outputDirectory.appendingPathComponent(child.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: child, to: destination)
        }
        if let remaining = try? fileManager.contentsOfDirectory(atPath: cacheDirectory.path),
           remaining.isEmpty {
            try? fileManager.removeItem(at: cacheDirectory)
        }
    }

    nonisolated static func fallbackDestination(
        itemID: String,
        downloadsDirectory: URL
    ) -> DirectDownloadDestination {
        let directory = downloadsDirectory.appendingPathComponent(
            sanitizedName(itemID),
            isDirectory: true
        )
        let parts = itemID.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        let rawName = parts.count >= 3 ? String(parts[2]) : (parts.last.map(String.init) ?? itemID)
        let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "Download" : trimmedName
        return DirectDownloadDestination(
            itemID: itemID,
            directory: directory,
            displayName: displayName,
            originalURL: URL(string: "https://download.invalid")!
        )
    }

    nonisolated static func sanitizedName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        var result = ""
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if scalar == " " {
                result.append("-")
            } else {
                result.append("_")
            }
        }
        if result.isEmpty || result == "." || result == ".." {
            result = "download"
        }
        if result.count > 120 {
            result = String(result.prefix(120))
        }
        return result
    }

    func downloadDirectory(forID id: String) -> URL {
        downloadsDirectory.appendingPathComponent(Self.sanitizedName(id), isDirectory: true)
    }

    func fileURL(in directory: URL, relativePath: String) -> URL {
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let components = trimmed.split(separator: "/").map(String.init)
        var url = directory
        for component in components where !component.isEmpty && component != "." && component != ".." {
            url = url.appendingPathComponent(component)
        }
        if components.isEmpty {
            url = directory.appendingPathComponent("video")
        }
        return url
    }

    func sanitizedFileName(_ raw: String) -> String {
        Self.sanitizedName(raw)
    }
}
