import Foundation
import Observation

public enum StreamCacheError: Error, LocalizedError, Equatable, Sendable {
    case notATorrentStream
    case missingInfoHash
    case noPlayableVideoFile
    case engineFailure(String)

    public var errorDescription: String? {
        switch self {
        case .notATorrentStream:
            return "Only P2P torrent Streams can be prepared in the Stream Cache."
        case .missingInfoHash:
            return "The Stream does not include a torrent info hash."
        case .noPlayableVideoFile:
            return "The torrent does not contain a playable video file."
        case .engineFailure(let message):
            return "Torrent engine error: \(message)"
        }
    }
}

/// The ready-to-play result of preparing a P2P Stream in the Stream Cache.
public struct PreparedTorrentStream: Sendable, Equatable {
    public let torrentID: Int
    public let fileIndex: Int
    public let streamURL: URL
    public let infoHash: String
    public let cacheDirectoryPath: String
    public let fileName: String
    public let fileSizeBytes: Int64

    public var cacheDirectoryURL: URL {
        URL(fileURLWithPath: cacheDirectoryPath, isDirectory: true)
    }

    public init(
        torrentID: Int,
        fileIndex: Int,
        streamURL: URL,
        infoHash: String,
        cacheDirectoryPath: String,
        fileName: String,
        fileSizeBytes: Int64
    ) {
        self.torrentID = torrentID
        self.fileIndex = fileIndex
        self.streamURL = streamURL
        self.infoHash = infoHash
        self.cacheDirectoryPath = cacheDirectoryPath
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
    }
}

/// Owns the bounded, auto-evicting Stream Cache: a size-capped pool of
/// temporary torrent data retained to speed up playback and resumption.
/// Never evicts active playbacks or persistent Downloads.
@MainActor
@Observable
public final class StreamCacheManager {
    @ObservationIgnored public let cacheDirectory: URL
    @ObservationIgnored private let engine: TorrentEngineProtocol
    @ObservationIgnored private let profileManager: ProfileManager
    @ObservationIgnored private var pinnedInfoHashes: Set<String> = []
    @ObservationIgnored private var activeTorrentIDsByHash: [String: Int] = [:]
    /// IDs of Download torrents the player is currently reading from.
    @ObservationIgnored private var borrowedDownloadTorrents: Set<Int> = []
    /// Info hashes whose Download torrents the player is reading from, kept so
    /// the ID set can be rebuilt after an engine restart.
    @ObservationIgnored private var borrowedDownloadHashes: Set<String> = []
    /// Info hashes being prepared: their directory exists before their entry.
    @ObservationIgnored private var preparingInfoHashes: [String: Int] = [:]
    /// Info hashes whose folder was handed to a Download this launch.
    @ObservationIgnored private var promotedInfoHashes: Set<String> = []
    @ObservationIgnored private let measureDirectory: (URL) -> Int64
    @ObservationIgnored private var didCleanUpOrphans = false
    /// Retries of a file selection the engine was not ready for, by info hash.
    @ObservationIgnored private var selectionRetries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let selectionRetryDelay: Duration
    private static let selectionRetryLimit = 200
    /// Invoked when an engine health check detected a dead server and
    /// restarted the engine, so the owner can repair cross-service state.
    @ObservationIgnored var onEngineRestart: (@MainActor () async -> Void)?

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    public init(
        engine: TorrentEngineProtocol,
        profileManager: ProfileManager,
        cacheDirectory: URL? = nil,
        measureDirectory: @escaping (URL) -> Int64 = StreamCacheManager.allocatedSize(of:),
        selectionRetryDelay: Duration = .seconds(3)
    ) {
        self.selectionRetryDelay = selectionRetryDelay
        self.measureDirectory = measureDirectory
        self.engine = engine
        self.profileManager = profileManager
        self.cacheDirectory = cacheDirectory ?? Self.defaultCacheDirectory()
    }

    public static func defaultCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches
            .appendingPathComponent("Vesper", isDirectory: true)
            .appendingPathComponent("StreamCache", isDirectory: true)
    }

    // MARK: - Preparing playback

    /// Prepares a torrent Stream for playback. Reuses cached data for the same
    /// info hash (refreshing `lastAccessedAt`), starts or resumes the torrent,
    /// and enforces the Stream Cache size cap via LRU eviction.
    public func prepareStream(
        stream: Stream,
        titleID: String,
        episodeID: String? = nil,
        infoHashOverride: String? = nil
    ) async throws -> PreparedTorrentStream {
        try await ensureBootstrapped()
        await ensureEngineHealthy()

        let magnetURI: String
        let sourceInfoHash: String?
        let sourceFileIndex: Int?
        let sourceFileName: String?

        switch stream.source {
        case .direct:
            throw StreamCacheError.notATorrentStream
        case .torrent(let magnet, let infoHash, let fileIndex, let fileName):
            magnetURI = magnet
            sourceInfoHash = infoHash
            sourceFileIndex = fileIndex
            sourceFileName = fileName
        }

        guard let infoHash = Self.normalizedInfoHash(infoHashOverride)
            ?? Self.normalizedInfoHash(sourceInfoHash)
            ?? Self.infoHash(fromMagnet: magnetURI) else {
            throw StreamCacheError.missingInfoHash
        }

        preparingInfoHashes[infoHash, default: 0] += 1
        defer {
            let remaining = (preparingInfoHashes[infoHash] ?? 1) - 1
            preparingInfoHashes[infoHash] = remaining > 0 ? remaining : nil
        }

        let existingEntry = profileManager.streamCache
            .filter { $0.infoHash.lowercased() == infoHash }
            .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
            .first

        if let borrowed = try await prepareFromDownload(
            infoHash: infoHash,
            preferredIndex: sourceFileIndex,
            preferredFileName: sourceFileName
        ) {
            return borrowed
        }

        let directoryURL = resolveDirectoryForPrepare(
            existingEntry: existingEntry,
            infoHash: infoHash
        )
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        var status: TorrentStatus
        if let managed = try? await engine.list(),
           let existingTorrent = managed.first(where: {
               $0.infoHash.lowercased() == infoHash
                   && sameDirectory($0.outputFolder, directoryURL)
           }) {
            if existingTorrent.paused {
                try await engine.resume(torrentID: existingTorrent.id)
            }
            status = try await engine.status(torrentID: existingTorrent.id)
        } else {
            let baseMagnet = magnetURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "magnet:?xt=urn:btih:\(infoHash)"
                : magnetURI
            let resolvedMagnet = TorrentMagnet.addingDefaultTrackersIfNeeded(to: baseMagnet)
            do {
                status = try await engine.addMagnet(
                    resolvedMagnet,
                    outputDirectory: directoryURL.path,
                    paused: false
                )
            } catch {
                removeIfEmpty(directoryURL)
                throw StreamCacheError.engineFailure(error.localizedDescription)
            }
        }
        guard sameDirectory(status.outputFolder, directoryURL) else {
            // Never stream from a torrent that opened in another folder (for
            // example a Download folder with the same info hash).
            if !status.outputFolder.isEmpty {
                try? await engine.remove(torrentID: status.id, deleteFiles: false)
            }
            throw StreamCacheError.engineFailure(
                "Torrent opened in unexpected folder: \(status.outputFolder)"
            )
        }

        let preferredIndex = sourceFileIndex ?? existingEntry?.fileIndex
        let preferredFileName = sourceFileName ?? existingEntry?.fileName
        guard let fileIndex = TorrentFileSelector.selectPrimaryVideoFile(
            from: status.files,
            preferredIndex: preferredIndex,
            preferredFileName: preferredFileName
        ) else {
            throw StreamCacheError.noPlayableVideoFile
        }

        // Focus the whole swarm on the file being streamed so a season pack or
        // multi-feature torrent does not waste bandwidth on other files.
        selectionRetries.removeValue(forKey: infoHash)?.cancel()
        var needsSelectionRetry = false
        if status.files.count > 1 {
            do {
                try await engine.selectOnlyFile(torrentID: status.id, fileIndex: fileIndex)
            } catch {
                needsSelectionRetry = true
            }
        }

        let selectedFile = status.files.first(where: { $0.index == fileIndex })
        let fileName = selectedFile?.name ?? preferredFileName ?? "video"
        let fileSize = selectedFile?.length ?? status.totalBytes
        let streamURL: URL
        do {
            streamURL = try await engine.streamURL(torrentID: status.id, fileIndex: fileIndex)
        } catch {
            throw StreamCacheError.engineFailure(error.localizedDescription)
        }

        let now = Date()
        var entry = existingEntry ?? StreamCacheEntry(
            id: "\(infoHash):\(fileIndex)",
            titleID: titleID,
            episodeID: episodeID,
            infoHash: infoHash,
            fileIndex: fileIndex,
            fileName: fileName,
            sizeBytes: fileSize,
            directoryPath: directoryURL.path,
            createdAt: now,
            lastAccessedAt: now
        )
        entry.titleID = titleID
        entry.episodeID = episodeID
        entry.infoHash = infoHash
        entry.fileIndex = fileIndex
        entry.fileName = fileName
        entry.sizeBytes = fileSize
        entry.directoryPath = directoryURL.path
        entry.lastAccessedAt = now
        try await profileManager.upsertStreamCacheEntry(entry)

        // Keep a single record per info hash.
        for duplicate in profileManager.streamCache
        where duplicate.infoHash.lowercased() == infoHash && duplicate.id != entry.id {
            try? await profileManager.removeStreamCacheEntry(id: duplicate.id)
        }

        pinnedInfoHashes.insert(infoHash)
        activeTorrentIDsByHash[infoHash] = status.id
        if needsSelectionRetry {
            retryFileSelection(torrentID: status.id, fileIndex: fileIndex, infoHash: infoHash)
        }
        await enforceCacheLimit()

        return PreparedTorrentStream(
            torrentID: status.id,
            fileIndex: fileIndex,
            streamURL: streamURL,
            infoHash: infoHash,
            cacheDirectoryPath: directoryURL.path,
            fileName: fileName,
            fileSizeBytes: fileSize
        )
    }

    /// Keeps trying to select the played file while the Stream is open. The
    /// engine refuses while it checks saved data, which can take minutes for a
    /// season pack; without a selection every episode would be downloaded.
    private func retryFileSelection(torrentID: Int, fileIndex: Int, infoHash: String) {
        selectionRetries[infoHash] = Task { [weak self, selectionRetryDelay] in
            for _ in 0..<Self.selectionRetryLimit {
                try? await Task.sleep(for: selectionRetryDelay)
                guard !Task.isCancelled, let self,
                      self.pinnedInfoHashes.contains(infoHash),
                      self.activeTorrentIDsByHash[infoHash] == torrentID else { return }
                // Selecting while the files are checked would block the engine
                // until it times out.
                guard let status = try? await self.engine.status(torrentID: torrentID),
                      status.state != "initializing", !Task.isCancelled else { continue }
                do {
                    try await self.engine.selectOnlyFile(torrentID: torrentID, fileIndex: fileIndex)
                    return
                } catch {
                    continue
                }
            }
        }
    }

    /// Plays from an unfinished Download's own torrent when one is in the
    /// session. librqbit keeps one torrent per info hash, so opening it in the
    /// Stream Cache instead would evict the Download and fetch its data twice.
    private func prepareFromDownload(
        infoHash: String,
        preferredIndex: Int?,
        preferredFileName: String?
    ) async throws -> PreparedTorrentStream? {
        let hasDownload = profileManager.downloads.contains {
            $0.infoHash?.lowercased() == infoHash && $0.state != .completed
        }
        guard hasDownload,
              let torrent = (try? await engine.list())?.first(where: {
                  $0.infoHash.lowercased() == infoHash
                      && !$0.outputFolder.isEmpty
                      && !isInsideCacheRoot($0.outputFolder)
              }),
              let fileIndex = TorrentFileSelector.selectPrimaryVideoFile(
                  from: torrent.files,
                  preferredIndex: preferredIndex,
                  preferredFileName: preferredFileName
              ),
              let file = torrent.files.first(where: { $0.index == fileIndex }),
              file.included else {
            return nil
        }

        let streamURL: URL
        do {
            if torrent.paused {
                try await engine.resume(torrentID: torrent.id)
            }
            streamURL = try await engine.streamURL(torrentID: torrent.id, fileIndex: fileIndex)
        } catch {
            throw StreamCacheError.engineFailure(error.localizedDescription)
        }
        borrowedDownloadTorrents.insert(torrent.id)
        borrowedDownloadHashes.insert(infoHash.lowercased())
        return PreparedTorrentStream(
            torrentID: torrent.id,
            fileIndex: fileIndex,
            streamURL: streamURL,
            infoHash: infoHash,
            cacheDirectoryPath: torrent.outputFolder,
            fileName: file.name,
            fileSizeBytes: file.length
        )
    }

    /// True while the player reads from a Download's torrent. The Download must
    /// not be removed from the session until playback ends.
    func isPlayingDownload(torrentID: Int) -> Bool {
        borrowedDownloadTorrents.contains(torrentID)
    }

    /// Stops seeding and peer traffic immediately when playback closes, while
    /// leaving buffered bytes in the Stream Cache (subject to the size cap).
    /// The concrete engine keeps the torrent paused in its session so the next
    /// play resumes without re-hashing the cached file.
    ///
    /// `torrentID` may predate an engine restart and now belong to another
    /// torrent, even a running Download, so the info hash decides.
    public func stopStreamingSession(torrentID: Int, infoHash: String) async {
        let hash = Self.normalizedInfoHash(infoHash) ?? infoHash.lowercased()
        selectionRetries.removeValue(forKey: hash)?.cancel()
        let liveID = await liveTorrentID(torrentID, infoHash: hash)
        if borrowedDownloadHashes.remove(hash) != nil {
            borrowedDownloadTorrents.remove(torrentID)
            if let liveID { borrowedDownloadTorrents.remove(liveID) }
            // Playing a paused Download resumed its torrent; a running one
            // carries on.
            let isDownloading = profileManager.downloads.contains {
                $0.infoHash?.lowercased() == hash && $0.state == .downloading
            }
            if !isDownloading, let liveID {
                try? await engine.pause(torrentID: liveID)
            }
            return
        }
        if let liveID {
            do {
                try await engine.endStreamingSession(torrentID: liveID)
            } catch {
                // If the engine cannot retain the paused torrent, remove it so
                // peer traffic still stops immediately.
                try? await engine.remove(torrentID: liveID, deleteFiles: false)
            }
        }
        activeTorrentIDsByHash.removeValue(forKey: hash)
        pinnedInfoHashes.remove(hash)
    }

    /// The ID `infoHash` has right now, or nil if the session no longer has it.
    private func liveTorrentID(_ torrentID: Int, infoHash: String) async -> Int? {
        guard let managed = try? await engine.list() else { return nil }
        let matches = managed.filter { $0.infoHash.lowercased() == infoHash }
        return matches.contains { $0.id == torrentID } ? torrentID : matches.first?.id
    }

    // MARK: - Engine restart recovery

    /// Probes a running engine before preparing a torrent. If the local HTTP
    /// server was dead and the engine restarted, stale state is repaired.
    private func ensureEngineHealthy() async {
        let health = await engine.ensureEngineHealthy()
        guard health == .restarted else { return }
        if let onEngineRestart {
            await onEngineRestart()
        } else {
            await recoverAfterEngineRestart()
        }
    }

    /// The engine is about to stop because nothing uses it, and its torrents
    /// come back under new IDs. They are found again by info hash.
    public func forgetTorrentIDs() {
        activeTorrentIDsByHash.removeAll()
        borrowedDownloadTorrents.removeAll()
    }

    /// Rebuilds torrent-ID mappings after the engine restarted. Torrents are
    /// restored from the session under new IDs, so the old IDs are dropped and
    /// re-derived from the engine's current list instead of being trusted.
    public func recoverAfterEngineRestart() async {
        if !profileManager.isBootstrapped {
            try? await profileManager.bootstrap()
        }
        activeTorrentIDsByHash.removeAll()
        borrowedDownloadTorrents.removeAll()
        guard let managed = try? await engine.list() else { return }
        let entryDirectories = profileManager.streamCache.map { resolvedDirectoryURL(for: $0) }
        for torrent in managed {
            let hash = torrent.infoHash.lowercased()
            let matchesEntry = entryDirectories.contains {
                sameDirectory(torrent.outputFolder, $0)
            }
            if isInsideCacheRoot(torrent.outputFolder) || matchesEntry {
                activeTorrentIDsByHash[hash] = torrent.id
            } else if borrowedDownloadHashes.contains(hash) {
                borrowedDownloadTorrents.insert(torrent.id)
            }
        }
    }

    // MARK: - Promotion into persistent Downloads

    /// Returns the cached directory for `infoHash` so DownloadManager can reuse
    /// its buffered bytes. Removes the Stream Cache entry and stops any active
    /// torrent so the caller can move the files into a Download directory.
    public func extractCachedDirectoryForDownload(infoHash: String) async throws -> URL? {
        try await ensureBootstrapped()
        guard let hash = Self.normalizedInfoHash(infoHash) else { return nil }
        guard let entry = profileManager.streamCache
            .filter({ $0.infoHash.lowercased() == hash })
            .sorted(by: { $0.lastAccessedAt > $1.lastAccessedAt })
            .first else {
            return nil
        }

        promotedInfoHashes.insert(hash)
        let directory = resolvedDirectoryURL(for: entry)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            try? await profileManager.removeStreamCacheEntry(id: entry.id)
            return nil
        }

        if let activeID = activeTorrentIDsByHash[hash] {
            try? await engine.remove(torrentID: activeID, deleteFiles: false)
            activeTorrentIDsByHash.removeValue(forKey: hash)
        } else if let managed = try? await engine.list() {
            for existingTorrent in managed where
                existingTorrent.infoHash.lowercased() == hash
                && (sameDirectory(existingTorrent.outputFolder, directory)
                    || isInsideCacheRoot(existingTorrent.outputFolder)) {
                try? await engine.remove(torrentID: existingTorrent.id, deleteFiles: false)
            }
        }
        pinnedInfoHashes.remove(hash)

        for duplicate in profileManager.streamCache where duplicate.infoHash.lowercased() == hash {
            try await profileManager.removeStreamCacheEntry(id: duplicate.id)
        }
        return directory
    }

    // MARK: - Maintenance

    /// Removes a single Stream Cache entry and its cached bytes without
    /// touching persistent Downloads.
    public func removeEntry(id: String) async {
        if !profileManager.isBootstrapped {
            try? await profileManager.bootstrap()
        }
        guard let entry = profileManager.streamCache.first(where: { $0.id == id }) else { return }
        await evict(entry)
    }

    public func clearAllCache() async {
        if !profileManager.isBootstrapped {
            try? await profileManager.bootstrap()
        }
        let entries = profileManager.streamCache
        let cachedHashes = Set(entries.map { $0.infoHash.lowercased() }).union(pinnedInfoHashes)
        let entryDirectories = entries.map { resolvedDirectoryURL(for: $0) }

        if let torrents = try? await engine.list() {
            for torrent in torrents {
                let insideCache = isInsideCacheRoot(torrent.outputFolder)
                let matchesEntry = entryDirectories.contains {
                    sameDirectory(torrent.outputFolder, $0)
                }
                if insideCache || (cachedHashes.contains(torrent.infoHash.lowercased()) && matchesEntry) {
                    try? await engine.remove(torrentID: torrent.id, deleteFiles: false)
                }
            }
        }

        for entry in entries {
            try? await profileManager.removeStreamCacheEntry(id: entry.id)
        }
        pinnedInfoHashes.removeAll()
        activeTorrentIDsByHash.removeAll()

        let fileManager = FileManager.default
        if let children = try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil
        ) {
            for child in children {
                try? fileManager.removeItem(at: child)
            }
        }
    }

    /// Space the Stream Cache takes up on disk right now.
    public func totalCacheBytes() -> Int64 {
        profileManager.streamCache.reduce(Int64(0)) { partial, entry in
            partial + measureDirectory(resolvedDirectoryURL(for: entry))
        }
    }

    private static let trashPrefix = ".trash-"

    /// Deletes torrent folders in the cache that no Stream Cache entry knows
    /// about, once per launch. Waits for a running engine, because only its
    /// session can say which folders are in use, and never starts one.
    public func cleanUpOrphanedDirectories() async {
        guard !didCleanUpOrphans, profileManager.isBootstrapped,
              await engine.isRunning(),
              let managed = try? await engine.list(),
              !didCleanUpOrphans else { return }
        didCleanUpOrphans = true

        let fileManager = FileManager.default
        let children = (try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        var trash = children.filter { $0.lastPathComponent.hasPrefix(Self.trashPrefix) }
        for folder in children {
            let hash = folder.lastPathComponent.lowercased()
            guard Self.looksLikeInfoHash(hash),
                  (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  !isInUse(hash: hash, folder: folder) else { continue }
            let torrents = managed.filter {
                $0.infoHash.lowercased() == hash || sameDirectory($0.outputFolder, folder)
            }
            guard torrents.allSatisfy({ $0.paused && sameDirectory($0.outputFolder, folder) }) else {
                continue
            }
            // The session must forget the torrent first, or it would later
            // trust saved progress for files that are gone.
            var isForgotten = true
            for torrent in torrents {
                do {
                    try await engine.remove(torrentID: torrent.id, deleteFiles: false)
                } catch {
                    isForgotten = false
                }
            }
            guard isForgotten, !isInUse(hash: hash, folder: folder) else { continue }
            // Renaming is instant, so a Stream prepared while the bytes are
            // being deleted gets a fresh folder.
            let discarded = cacheDirectory.appendingPathComponent(
                Self.trashPrefix + UUID().uuidString,
                isDirectory: true
            )
            if (try? fileManager.moveItem(at: folder, to: discarded)) != nil {
                trash.append(discarded)
            }
        }
        guard !trash.isEmpty else { return }
        let discarded = trash
        await Task.detached(priority: .utility) {
            for folder in discarded {
                try? FileManager.default.removeItem(at: folder)
            }
        }.value
    }

    private static func looksLikeInfoHash(_ name: String) -> Bool {
        (name.count == 40 && name.allSatisfy(\.isHexDigit))
            || (name.count == 32 && name.allSatisfy { $0.isLetter || $0.isNumber })
    }

    private func isInUse(hash: String, folder: URL) -> Bool {
        pinnedInfoHashes.contains(hash)
            || preparingInfoHashes[hash] != nil
            || promotedInfoHashes.contains(hash)
            || activeTorrentIDsByHash[hash] != nil
            || borrowedDownloadHashes.contains(hash)
            || profileManager.streamCache.contains {
                $0.infoHash.lowercased() == hash
                    || sameDirectory(resolvedDirectoryURL(for: $0).path, folder)
            }
            || profileManager.downloads.contains {
                $0.infoHash?.lowercased() == hash || ($0.outputPath + "/").contains("/\(hash)/")
            }
    }

    private func removeIfEmpty(_ directory: URL) {
        guard isInsideCacheRoot(directory.path), !sameDirectory(directory.path, cacheDirectory),
              let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              contents.isEmpty else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - LRU eviction

    private func enforceCacheLimit() async {
        let limit = profileManager.settings.streamCacheLimitBytes
        let entries = profileManager.streamCache
        var sizes: [String: Int64] = [:]
        var total: Int64 = 0
        for entry in entries {
            let size = reservedSize(of: entry)
            sizes[entry.id] = size
            total += size
        }
        guard total > limit else { return }

        let downloadHashes = Set(
            profileManager.downloads.compactMap { $0.infoHash?.lowercased() }
        )
        let candidates = entries
            .filter { entry in
                let hash = entry.infoHash.lowercased()
                return !pinnedInfoHashes.contains(hash)
                    && !downloadHashes.contains(hash)
            }
            .sorted { lhs, rhs in
                if lhs.lastAccessedAt != rhs.lastAccessedAt {
                    return lhs.lastAccessedAt < rhs.lastAccessedAt
                }
                return lhs.id < rhs.id
            }

        for victim in candidates {
            if total <= limit { break }
            await evict(victim)
            total -= sizes[victim.id] ?? 0
            sizes.removeValue(forKey: victim.id)
        }
    }

    private func evict(_ entry: StreamCacheEntry) async {
        let hash = entry.infoHash.lowercased()
        let directory = resolvedDirectoryURL(for: entry)
        if let activeID = activeTorrentIDsByHash[hash] {
            try? await engine.remove(torrentID: activeID, deleteFiles: false)
            activeTorrentIDsByHash.removeValue(forKey: hash)
        } else if let managed = try? await engine.list() {
            for existingTorrent in managed where
                existingTorrent.infoHash.lowercased() == hash
                && (sameDirectory(existingTorrent.outputFolder, directory)
                    || isInsideCacheRoot(existingTorrent.outputFolder)) {
                try? await engine.remove(torrentID: existingTorrent.id, deleteFiles: false)
            }
        }

        if isInsideCacheRoot(directory.path),
           !sameDirectory(directory.path, cacheDirectory),
           FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
        try? await profileManager.removeStreamCacheEntry(id: entry.id)
        pinnedInfoHashes.remove(hash)
    }

    /// Space to set aside for an entry: what it occupies, or the whole file
    /// for one being played, which is about to be downloaded.
    private func reservedSize(of entry: StreamCacheEntry) -> Int64 {
        let onDisk = measureDirectory(resolvedDirectoryURL(for: entry))
        guard pinnedInfoHashes.contains(entry.infoHash.lowercased()) else { return onDisk }
        return max(onDisk, entry.sizeBytes)
    }

    // MARK: - Path comparison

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

    private func isInsideCacheRoot(_ path: String) -> Bool {
        let target = Self.normalizedPath(path)
        let root = Self.normalizedPath(cacheDirectory.path)
        guard !target.isEmpty, !root.isEmpty else { return false }
        if target == root { return true }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return target.hasPrefix(prefix)
    }

    // MARK: - Directory resolution

    private func canonicalDirectoryURL(for infoHash: String) -> URL {
        cacheDirectory.appendingPathComponent(infoHash.lowercased(), isDirectory: true)
    }

    /// Resolves a Stream Cache entry under the current container's cache root.
    /// `StreamCacheEntry.directoryPath` is persisted as an absolute path, which
    /// goes stale when iOS moves the app container; the canonical
    /// `<cacheDirectory>/<infoHash>` location wins in that case.
    private func resolvedDirectoryURL(for entry: StreamCacheEntry) -> URL {
        let canonical = canonicalDirectoryURL(for: entry.infoHash)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: canonical.path) {
            return canonical
        }
        let stored = URL(fileURLWithPath: entry.directoryPath, isDirectory: true)
        if !entry.directoryPath.isEmpty, fileManager.fileExists(atPath: stored.path) {
            return stored
        }
        return canonical
    }

    private func resolveDirectoryForPrepare(
        existingEntry: StreamCacheEntry?,
        infoHash: String
    ) -> URL {
        let canonical = canonicalDirectoryURL(for: infoHash)
        guard let entry = existingEntry, !entry.directoryPath.isEmpty else {
            return canonical
        }
        let fileManager = FileManager.default
        let stored = URL(fileURLWithPath: entry.directoryPath, isDirectory: true)
        guard stored.standardizedFileURL.path != canonical.standardizedFileURL.path else {
            return canonical
        }
        guard !fileManager.fileExists(atPath: canonical.path),
              fileManager.fileExists(atPath: stored.path) else {
            return canonical
        }
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        do {
            try fileManager.moveItem(at: stored, to: canonical)
            return canonical
        } catch {
            if (try? fileManager.copyItem(at: stored, to: canonical)) != nil {
                try? fileManager.removeItem(at: stored)
                return canonical
            }
            return stored
        }
    }

    /// Bytes the files under `url` occupy on disk. Torrent files are sparse:
    /// a season pack's files have their full length from the start, whatever
    /// has been downloaded.
    public nonisolated static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: - Helpers

    private func ensureBootstrapped() async throws {
        if !profileManager.isBootstrapped {
            try await profileManager.bootstrap()
        }
    }

    public nonisolated static func normalizedInfoHash(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.lowercased()
    }

    public nonisolated static func infoHash(fromMagnet magnet: String) -> String? {
        let trimmed = magnet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let query: Substring
        if let questionIndex = trimmed.firstIndex(of: "?") {
            query = trimmed[trimmed.index(after: questionIndex)...]
        } else {
            query = Substring(trimmed)
        }
        for component in query.split(separator: "&") {
            let pair = component.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0].lowercased() == "xt" else { continue }
            let value = String(pair[1]).removingPercentEncoding ?? String(pair[1])
            if value.lowercased().hasPrefix("urn:btih:") {
                let hash = String(value.dropFirst("urn:btih:".count))
                if !hash.isEmpty {
                    return hash.lowercased()
                }
            }
        }
        return nil
    }
}
