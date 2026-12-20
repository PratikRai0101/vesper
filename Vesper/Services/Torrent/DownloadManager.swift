import Foundation
import Observation

public enum DownloadManagerError: Error, LocalizedError, Equatable, Sendable {
    case downloadNotFound(String)
    case invalidStream
    case missingMagnetOrInfoHash
    case missingDirectSource(String)
    case torrentEngineFailure(String)
    case directDownloadFailed(Int)

    public var errorDescription: String? {
        switch self {
        case .downloadNotFound(let id):
            return "Download not found: \(id)"
        case .invalidStream:
            return "The Stream is not a torrent Stream."
        case .missingMagnetOrInfoHash:
            return "The Download does not include a magnet URI."
        case .missingDirectSource(let id):
            return "The direct Download source is unavailable: \(id)"
        case .torrentEngineFailure(let message):
            return "Torrent engine error: \(message)"
        case .directDownloadFailed(let status):
            return "Direct Download failed with HTTP status \(status)."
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

/// Manages persistent Downloads under `Application Support/Vesper/Downloads/`.
/// Supports P2P torrent Downloads with byte-reuse from the Stream Cache and
/// direct HTTP Downloads. Stops seeding the instant a Download completes and
/// drives `BackgroundDownloadKeepAlive` while the queue is active.
@MainActor
@Observable
public final class DownloadManager {
    @ObservationIgnored public let downloadsDirectory: URL
    @ObservationIgnored private let profileManager: ProfileManager
    @ObservationIgnored private let torrentEngine: TorrentEngineProtocol
    @ObservationIgnored private let streamCacheManager: StreamCacheManager?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let pollInterval: TimeInterval
    public let backgroundKeepAlive: BackgroundDownloadKeepAlive

    @ObservationIgnored private var torrentIDsByDownloadID: [String: Int] = [:]
    @ObservationIgnored private var downloadIDsByTorrentID: [Int: String] = [:]
    @ObservationIgnored private var directTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var directSources: [String: DirectSource] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var didLoadPersistentState = false
    @ObservationIgnored private var isRecoveringFromEngineRestart = false
    /// Invoked when an engine health check restarted a dead engine, so the
    /// owner can repair cross-service state (stream cache, player).
    @ObservationIgnored var onEngineRestart: (@MainActor () async -> Void)?

    public private(set) var downloads: [DownloadItem] = []
    public private(set) var liveTransferStats: [String: DownloadLiveStats] = [:]

    public var downloadSpeeds: [String: Int64] {
        liveTransferStats.mapValues(\.downloadSpeedBps)
    }

    public var peerCounts: [String: Int] {
        liveTransferStats.mapValues(\.livePeers)
    }

    private struct DirectSource: Sendable {
        var url: URL?
        var headers: [String: String]
    }

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    public init(
        profileManager: ProfileManager,
        torrentEngine: TorrentEngineProtocol,
        streamCacheManager: StreamCacheManager? = nil,
        backgroundKeepAlive: BackgroundDownloadKeepAlive? = nil,
        session: URLSession = .shared,
        downloadsDirectory: URL? = nil,
        pollInterval: TimeInterval = 0.5
    ) {
        self.profileManager = profileManager
        self.torrentEngine = torrentEngine
        self.streamCacheManager = streamCacheManager
        self.backgroundKeepAlive = backgroundKeepAlive ?? BackgroundDownloadKeepAlive()
        self.session = session
        self.downloadsDirectory = downloadsDirectory
            ?? LocalStore.defaultBaseDirectory().appendingPathComponent("Downloads", isDirectory: true)
        self.pollInterval = max(0.01, pollInterval)
        if profileManager.isBootstrapped {
            self.downloads = profileManager.downloads
            self.didLoadPersistentState = true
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
        await ensureEngineHealthyForTorrentStart()

        let resolvedHash = StreamCacheManager.normalizedInfoHash(infoHash)
            ?? StreamCacheManager.infoHash(fromMagnet: magnetURI)
            ?? "unknown-\(UUID().uuidString.lowercased())"
        let itemID = "\(titleID):\(episodeID ?? displayName)"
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

        var status: TorrentStatus
        do {
            status = try await torrentEngine.addMagnet(
                resolvedMagnet,
                outputDirectory: outputDirectory.path,
                paused: false
            )
            if status.paused && !status.finished {
                // A restored torrent (or a cached stream left paused in the
                // session) comes back as AlreadyManaged paused.
                try await torrentEngine.resume(torrentID: status.id)
                status = try await torrentEngine.status(torrentID: status.id)
            }
            guard sameDirectory(status.outputFolder, outputDirectory) else {
                if !status.outputFolder.isEmpty {
                    try? await torrentEngine.remove(torrentID: status.id, deleteFiles: false)
                }
                throw DownloadManagerError.torrentEngineFailure(
                    "Torrent opened in unexpected folder: \(status.outputFolder)"
                )
            }
        } catch {
            let failed = DownloadItem(
                id: itemID,
                titleID: titleID,
                episodeID: episodeID,
                displayName: displayName,
                infoHash: resolvedHash,
                magnetURI: resolvedMagnet,
                fileIndex: fileIndex,
                outputPath: outputDirectory.path,
                state: .failed,
                errorMessage: error.localizedDescription
            )
            try? await persist(failed)
            refreshKeepAlive()
            throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
        }

        let selectedIndex = TorrentFileSelector.selectPrimaryVideoFile(
            from: status.files,
            preferredIndex: fileIndex,
            preferredFileName: fileName
        ) ?? fileIndex ?? 0
        let selectedFile = status.files.first(where: { $0.index == selectedIndex })
        let resolvedFileName = selectedFile?.name
            ?? fileName
            ?? sanitizedFileName(displayName)
        let expectedURL = fileURL(in: outputDirectory, relativePath: resolvedFileName)
        let totalBytes = selectedFile?.length ?? status.totalBytes

        torrentIDsByDownloadID[itemID] = status.id
        downloadIDsByTorrentID[status.id] = itemID

        let item = DownloadItem(
            id: itemID,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            infoHash: status.infoHash.isEmpty ? resolvedHash : status.infoHash.lowercased(),
            magnetURI: resolvedMagnet,
            fileIndex: selectedIndex,
            outputPath: expectedURL.path,
            totalBytes: totalBytes,
            downloadedBytes: status.progressBytes,
            state: effectiveState(for: status),
            createdAt: Date(),
            completedAt: status.finished ? Date() : nil,
            errorMessage: status.error
        )
        try await persist(item)

        if status.finished {
            await finishTorrentDownload(itemID: itemID, status: status)
            updatePolling()
            refreshKeepAlive()
            return downloads.first(where: { $0.id == itemID }) ?? item
        }

        if isEffectivelyPaused(status) {
            liveTransferStats.removeValue(forKey: itemID)
        } else {
            liveTransferStats[itemID] = DownloadLiveStats(
                downloadSpeedBps: status.downloadSpeedBps,
                uploadSpeedBps: status.uploadSpeedBps,
                livePeers: status.livePeers,
                seenPeers: status.seenPeers
            )
        }

        updatePolling()
        refreshKeepAlive()
        return downloads.first(where: { $0.id == itemID }) ?? item
    }

    @discardableResult
    public func enqueueDirectDownload(
        url: URL,
        titleID: String,
        episodeID: String? = nil,
        displayName: String,
        headers: [String: String] = [:]
    ) async throws -> DownloadItem {
        await ensureLoaded()

        let itemID = "\(titleID):\(episodeID ?? displayName)"
        let directory = downloadDirectory(forID: itemID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(directFileName(for: url, displayName: displayName))

        let item = DownloadItem(
            id: itemID,
            titleID: titleID,
            episodeID: episodeID,
            displayName: displayName,
            infoHash: nil,
            magnetURI: nil,
            fileIndex: nil,
            outputPath: destination.path,
            totalBytes: 0,
            downloadedBytes: 0,
            state: .downloading,
            createdAt: Date()
        )
        directSources[itemID] = DirectSource(url: url, headers: headers)
        try await persist(item)
        startDirectDownloadTask(for: item)
        refreshKeepAlive()
        return item
    }

    // MARK: - Controls

    public func pause(id: String) async throws {
        await ensureLoaded()
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        var item = downloads[index]
        guard item.state != .completed else { return }

        if let torrentID = torrentIDsByDownloadID[id] {
            do {
                try await torrentEngine.pause(torrentID: torrentID)
            } catch {
                throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
            }
        } else if item.magnetURI != nil,
                  let hash = StreamCacheManager.normalizedInfoHash(item.infoHash),
                  let managed = try? await torrentEngine.list(),
                  let existing = managed.first(where: {
                      $0.infoHash.lowercased() == hash
                          && matchesDownloadFolder(
                              $0.outputFolder,
                              item: item,
                              id: id
                          )
                  }) {
            do {
                try await torrentEngine.pause(torrentID: existing.id)
            } catch {
                throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
            }
            torrentIDsByDownloadID[id] = existing.id
            downloadIDsByTorrentID[existing.id] = id
        } else {
            directTasks[id]?.cancel()
            directTasks.removeValue(forKey: id)
        }
        item.state = .paused
        downloads[index] = item
        try await persist(item)
        liveTransferStats.removeValue(forKey: id)
        updatePolling()
        refreshKeepAlive()
    }

    public func resume(id: String) async throws {
        await ensureLoaded()
        await ensureEngineHealthyForTorrentStart()
        guard let index = downloads.firstIndex(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }
        var item = downloads[index]
        guard item.state != .completed else { return }

        if item.magnetURI != nil {
            if let torrentID = torrentIDsByDownloadID[id] {
                do {
                    try await torrentEngine.resume(torrentID: torrentID)
                } catch {
                    throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
                }
                item.state = .downloading
            } else {
                let directory = downloadDirectory(forID: id)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                guard let magnet = item.magnetURI, !magnet.isEmpty else {
                    throw DownloadManagerError.missingMagnetOrInfoHash
                }
                do {
                    let resolvedMagnet = TorrentMagnet.addingDefaultTrackersIfNeeded(to: magnet)
                    var status = try await torrentEngine.addMagnet(
                        resolvedMagnet,
                        outputDirectory: directory.path,
                        paused: false
                    )
                    if status.paused && !status.finished {
                        try await torrentEngine.resume(torrentID: status.id)
                        status = try await torrentEngine.status(torrentID: status.id)
                    }
                    guard sameDirectory(status.outputFolder, directory) else {
                        if !status.outputFolder.isEmpty {
                            try? await torrentEngine.remove(torrentID: status.id, deleteFiles: false)
                        }
                        throw DownloadManagerError.torrentEngineFailure(
                            "Torrent opened in unexpected folder: \(status.outputFolder)"
                        )
                    }
                    torrentIDsByDownloadID[id] = status.id
                    downloadIDsByTorrentID[status.id] = id
                    let preferredName = item.outputPath.isEmpty
                        ? nil
                        : URL(fileURLWithPath: item.outputPath).lastPathComponent
                    if let selectedIndex = TorrentFileSelector.selectPrimaryVideoFile(
                        from: status.files,
                        preferredIndex: item.fileIndex,
                        preferredFileName: preferredName
                    ) {
                        item.fileIndex = selectedIndex
                    }
                    if let file = status.files.first(where: { $0.index == item.fileIndex ?? -1 }) {
                        item.outputPath = fileURL(in: directory, relativePath: file.name).path
                        item.totalBytes = max(item.totalBytes, file.length)
                    }
                    item.downloadedBytes = status.progressBytes
                    item.state = effectiveState(for: status)
                    liveTransferStats[id] = DownloadLiveStats(
                        downloadSpeedBps: status.downloadSpeedBps,
                        uploadSpeedBps: status.uploadSpeedBps,
                        livePeers: status.livePeers,
                        seenPeers: status.seenPeers
                    )
                } catch {
                    throw DownloadManagerError.torrentEngineFailure(error.localizedDescription)
                }
            }
        } else {
            guard directSources[id]?.url != nil else {
                throw DownloadManagerError.missingDirectSource(id)
            }
            item.state = .downloading
            startDirectDownloadTask(for: item)
        }

        downloads[index] = item
        try await persist(item)
        updatePolling()
        refreshKeepAlive()
    }

    public func delete(id: String) async throws {
        await ensureLoaded()
        guard let item = downloads.first(where: { $0.id == id }) else {
            throw DownloadManagerError.downloadNotFound(id)
        }

        directTasks[id]?.cancel()
        directTasks.removeValue(forKey: id)
        directSources.removeValue(forKey: id)

        let directory = downloadDirectory(forID: id)
        if let torrentID = torrentIDsByDownloadID[id] {
            try? await torrentEngine.remove(torrentID: torrentID, deleteFiles: true)
            torrentIDsByDownloadID.removeValue(forKey: id)
            downloadIDsByTorrentID.removeValue(forKey: torrentID)
        } else if item.magnetURI != nil,
                  let hash = StreamCacheManager.normalizedInfoHash(item.infoHash),
                  let managed = try? await torrentEngine.list() {
            for existing in managed where
                existing.infoHash.lowercased() == hash
                && matchesDownloadFolder(existing.outputFolder, item: item, id: id) {
                try? await torrentEngine.remove(torrentID: existing.id, deleteFiles: true)
            }
        }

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

    /// Rebuilds torrent-ID mappings after the engine restarted and resumes
    /// torrent Downloads that were `.downloading`. Restored torrents come back
    /// paused under new IDs, so stale IDs are discarded instead of trusted.
    public func recoverAfterEngineRestart() async {
        guard !isRecoveringFromEngineRestart else { return }
        isRecoveringFromEngineRestart = true
        defer { isRecoveringFromEngineRestart = false }
        await ensureLoaded()

        guard let managed = try? await torrentEngine.list() else {
            updatePolling()
            refreshKeepAlive()
            return
        }
        torrentIDsByDownloadID.removeAll()
        downloadIDsByTorrentID.removeAll()
        let downloadingItems = downloads.filter {
            $0.state == .downloading && $0.magnetURI != nil
        }
        for item in downloadingItems {
            guard let hash = StreamCacheManager.normalizedInfoHash(item.infoHash) else {
                continue
            }
            guard let match = managed.first(where: {
                $0.infoHash.lowercased() == hash
                    && matchesDownloadFolder($0.outputFolder, item: item, id: item.id)
            }) else {
                // The restored session no longer lists the torrent; let the
                // normal resume path re-add it from the stored magnet.
                do {
                    try await resume(id: item.id)
                } catch {
                    await markTorrentDownloadFailed(itemID: item.id, error: error)
                }
                continue
            }

            var status = match
            if status.paused && !status.finished {
                do {
                    try await torrentEngine.resume(torrentID: status.id)
                    status = try await torrentEngine.status(torrentID: status.id)
                } catch {
                    await markTorrentDownloadFailed(itemID: item.id, error: error)
                    continue
                }
            }
            torrentIDsByDownloadID[item.id] = status.id
            downloadIDsByTorrentID[status.id] = item.id
            await apply(status: status, toItemID: item.id)
        }
        updatePolling()
        refreshKeepAlive()
    }

    private func markTorrentDownloadFailed(itemID id: String, error: Error) async {
        guard let index = downloads.firstIndex(where: { $0.id == id }),
              downloads[index].state == .downloading else {
            return
        }
        var updated = downloads[index]
        updated.state = .failed
        updated.errorMessage = error.localizedDescription
        downloads[index] = updated
        liveTransferStats.removeValue(forKey: id)
        if let torrentID = torrentIDsByDownloadID.removeValue(forKey: id) {
            downloadIDsByTorrentID.removeValue(forKey: torrentID)
        }
        try? await persist(updated)
    }

    // MARK: - Polling and status application

    /// Manually polls all active torrent Downloads. The periodic polling loop
    /// calls this automatically while torrent transfers are active.
    public func refresh() async {
        await ensureLoaded()
        let activeItems = downloads.filter {
            $0.state == .downloading && torrentIDsByDownloadID[$0.id] != nil
        }
        for item in activeItems {
            guard let torrentID = torrentIDsByDownloadID[item.id] else { continue }
            do {
                let status = try await torrentEngine.status(torrentID: torrentID)
                await apply(status: status, toItemID: item.id)
            } catch {
                // A failed lookup usually means the engine restarted and the
                // old torrent ID is stale. Rebuild from the live session
                // instead of failing Downloads on a dead ID.
                await recoverAfterEngineRestart()
                return
            }
        }
        updatePolling()
        refreshKeepAlive()
    }

    private func apply(status: TorrentStatus, toItemID id: String) async {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        var item = downloads[index]

        if let error = status.error, !status.finished {
            item.state = .failed
            item.errorMessage = error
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
        item.completedAt = Date()
        item.errorMessage = nil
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
        refreshKeepAlive()
    }

    private func updatePolling() {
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

    // MARK: - Direct HTTP downloads

    private func startDirectDownloadTask(for item: DownloadItem) {
        directTasks[item.id]?.cancel()
        guard let source = directSources[item.id], let url = source.url else { return }
        let itemID = item.id
        let destination = URL(fileURLWithPath: item.outputPath)
        let session = self.session
        let headers = source.headers
        directTasks[itemID] = Task { [weak self] in
            await self?.performDirectDownload(
                itemID: itemID,
                url: url,
                headers: headers,
                destination: destination,
                session: session
            )
        }
    }

    private func performDirectDownload(
        itemID: String,
        url: URL,
        headers: [String: String],
        destination: URL,
        session: URLSession
    ) async {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 60
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (temporaryURL, response) = try await session.download(for: request)
            if Task.isCancelled { return }
            guard let http = response as? HTTPURLResponse else {
                throw DownloadManagerError.directDownloadFailed(-1)
            }
            guard (200...299).contains(http.statusCode) else {
                throw DownloadManagerError.directDownloadFailed(http.statusCode)
            }
            let fileManager = FileManager.default
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)

            guard let index = downloads.firstIndex(where: { $0.id == itemID }) else { return }
            var item = downloads[index]
            guard item.state == .downloading else { return }
            let attributes = try? fileManager.attributesOfItem(atPath: destination.path)
            let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            if fileSize > 0 {
                item.totalBytes = fileSize
            } else if http.expectedContentLength > 0 {
                item.totalBytes = http.expectedContentLength
            }
            item.downloadedBytes = item.totalBytes
            item.state = .completed
            item.completedAt = Date()
            item.errorMessage = nil
            try? await persist(item)
            if let latestIndex = downloads.firstIndex(where: { $0.id == itemID }) {
                downloads[latestIndex] = item
            }
            directTasks.removeValue(forKey: itemID)
            refreshKeepAlive()
        } catch {
            if Task.isCancelled || error is CancellationError {
                return
            }
            guard let index = downloads.firstIndex(where: { $0.id == itemID }) else { return }
            var item = downloads[index]
            if item.state == .downloading {
                item.state = .failed
                item.errorMessage = error.localizedDescription
                downloads[index] = item
                try? await persist(item)
            }
            directTasks.removeValue(forKey: itemID)
            refreshKeepAlive()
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

    private func isEffectivelyPaused(_ status: TorrentStatus) -> Bool {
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

    private func matchesDownloadFolder(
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

    private func ensureLoaded() async {
        if !profileManager.isBootstrapped {
            try? await profileManager.bootstrap()
        }
        if !didLoadPersistentState {
            downloads = profileManager.downloads
            didLoadPersistentState = true
        }
    }

    private func persist(_ item: DownloadItem) async throws {
        if let index = downloads.firstIndex(where: { $0.id == item.id }) {
            downloads[index] = item
        } else {
            downloads.append(item)
        }
        try await profileManager.upsertDownload(item)
    }

    private func refreshKeepAlive() {
        let hasActive = downloads.contains { $0.state == .queued || $0.state == .downloading }
        backgroundKeepAlive.hasActiveDownloads = hasActive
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

    private func downloadDirectory(forID id: String) -> URL {
        downloadsDirectory.appendingPathComponent(sanitizedFileName(id), isDirectory: true)
    }

    private func fileURL(in directory: URL, relativePath: String) -> URL {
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

    private func directFileName(for url: URL, displayName: String) -> String {
        let fromURL = url.lastPathComponent
        let raw = fromURL.isEmpty ? displayName : fromURL
        let sanitized = sanitizedFileName(raw)
        return sanitized.isEmpty ? "download" : sanitized
    }

    private func sanitizedFileName(_ raw: String) -> String {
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
}
