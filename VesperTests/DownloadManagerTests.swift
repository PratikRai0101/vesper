import XCTest
@testable import Vesper

@MainActor
final class DownloadManagerTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = try TorrentTestSupport.makeTemporaryDirectory(label)
        temporaryDirectories.append(directory)
        return directory
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func makeDownloadManager(
        engine: FakeTorrentEngine,
        streamCache: StreamCacheManager? = nil,
        keepAlive: BackgroundDownloadKeepAlive,
        downloadsDirectory: URL,
        directTransport: DirectDownloadTransport? = nil,
        pollInterval: TimeInterval = 0.05
    ) async throws -> (ProfileManager, DownloadManager) {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            streamCacheManager: streamCache,
            backgroundKeepAlive: keepAlive,
            directTransport: directTransport ?? FakeDirectDownloadTransport(),
            downloadsDirectory: downloadsDirectory,
            pollInterval: pollInterval,
            directProgressInterval: 0.01,
            directPersistInterval: 0.05
        )
        return (profileManager, manager)
    }

    private func makePlayableDownload() async throws -> (
        FakeTorrentEngine, StreamCacheManager, DownloadManager, DownloadItem, String
    ) {
        let engine = FakeTorrentEngine()
        await engine.configure(files: [TorrentFile(index: 0, name: "Movie.mkv", length: 100)])
        await engine.setSuspendPausesTorrent(true)
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: try makeDirectory("store")
        )
        let cache = StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: try makeDirectory("cache")
        )
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            streamCacheManager: cache,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            downloadsDirectory: try makeDirectory("downloads"),
            pollInterval: 60
        )
        let hash = String(repeating: "d", count: 40)
        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:550",
            episodeID: nil,
            displayName: "Movie"
        )
        return (engine, cache, manager, item, hash)
    }

    func testPlayingAnActiveDownloadKeepsItDownloadingUntilPlaybackEnds() async throws {
        let (engine, cache, manager, item, hash) = try await makePlayableDownload()
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream", infoHash: hash),
            titleID: "tmdb:550"
        )
        let added = await engine.addedTorrents
        var removals = await engine.removals
        XCTAssertEqual(added.count, 1, "Playback must reuse the Download's torrent")
        XCTAssertTrue(removals.isEmpty)
        XCTAssertEqual(prepared.torrentID, added.first?.torrentID)

        let current = await engine.currentStatus(id: prepared.torrentID)
        var finished = try XCTUnwrap(current)
        finished.finished = true
        finished.progressBytes = 100
        await engine.setStatus(finished)
        await manager.refresh()
        removals = await engine.removals
        XCTAssertTrue(removals.isEmpty, "Finishing must not cut off the player")
        XCTAssertEqual(manager.downloads.first { $0.id == item.id }?.state, .downloading)

        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hash)
        let paused = await engine.pausedTorrentIDs
        XCTAssertTrue(paused.isEmpty, "Closing the player must not pause the Download")
        await manager.refresh()
        XCTAssertEqual(manager.downloads.first { $0.id == item.id }?.state, .completed)
    }

    func testPlayingAPausedDownloadPausesItAgainAfterwards() async throws {
        let (engine, cache, manager, item, hash) = try await makePlayableDownload()
        try await manager.pause(id: item.id)
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream", infoHash: hash),
            titleID: "tmdb:550"
        )
        var status = await engine.currentStatus(id: prepared.torrentID)
        XCTAssertEqual(status?.paused, false)
        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hash)
        status = await engine.currentStatus(id: prepared.torrentID)
        XCTAssertEqual(status?.paused, true)
        XCTAssertEqual(manager.downloads.first { $0.id == item.id }?.state, .paused)
    }

    func testByteReusePromotionMovesCacheBytesAndRemovesCacheEntry() async throws {
        let cacheDirectory = try makeDirectory("cache")
        let downloadsDirectory = try makeDirectory("downloads")
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 50_000_000)
        await engine.configure(files: [file])

        let storeDirectory = try makeDirectory("store")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let cache = StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: cacheDirectory
        )
        let hash = String(repeating: "a", count: 40)
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream", infoHash: hash),
            titleID: "tmdb:550",
            episodeID: nil,
            infoHashOverride: nil
        )
        let cachedFile = URL(fileURLWithPath: prepared.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("Movie.mkv")
        try Data("cached-bytes".utf8).write(to: cachedFile)
        XCTAssertEqual(profileManager.streamCache.count, 1)

        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )

        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:550",
            episodeID: nil,
            displayName: "Movie"
        )

        XCTAssertTrue(profileManager.streamCache.isEmpty, "Cache entry must be removed on promotion")
        let outputDirectory = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent()
        let promotedFile = outputDirectory.appendingPathComponent("Movie.mkv")
        XCTAssertEqual(try Data(contentsOf: promotedFile), Data("cached-bytes".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: prepared.cacheDirectoryPath),
            "Cache directory should be emptied after moving its bytes"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedFile.path))

        let addedTorrents = await engine.addedTorrents
        XCTAssertEqual(addedTorrents.count, 2)
        XCTAssertEqual(addedTorrents.last?.outputDirectory, outputDirectory.path)
        let promotedMagnet = try XCTUnwrap(addedTorrents.last?.magnetURI)
        XCTAssertTrue(
            promotedMagnet.hasPrefix("magnet:?xt=urn:btih:\(hash)&tr="),
            "Bare magnets should receive default public trackers: \(promotedMagnet)"
        )
        XCTAssertEqual(item.state, .downloading)
        XCTAssertEqual(item.infoHash, hash)
        XCTAssertEqual(item.outputPath, promotedFile.path)
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertEqual(driver.startCount, 1)

        let removals = await engine.removals
        XCTAssertTrue(
            removals.contains { $0.torrentID == prepared.torrentID && $0.deleteFiles == false }
        )

        try await manager.delete(id: item.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputDirectory.path))
        XCTAssertTrue(profileManager.downloads.isEmpty)
        XCTAssertFalse(keepAlive.isActive)
    }

    func testCompletionStopsSeedingAndTurnsOffKeepAlive() async throws {
        let downloadsDirectory = try makeDirectory("downloads")
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Episode.mkv", length: 1_000)
        await engine.configure(files: [file], totalBytes: 1_000, progressBytes: 0)
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let (profileManager, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 0.02
        )
        let hash = String(repeating: "b", count: 40)

        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:1396",
            episodeID: "tmdb:1396:s1e1",
            displayName: "Episode.mkv"
        )
        XCTAssertEqual(item.state, .downloading)
        XCTAssertTrue(keepAlive.isActive)
        let added = await engine.addedTorrents
        let torrentID = try XCTUnwrap(added.first?.torrentID)

        // Simulate librqbit having written the completed video file.
        let expectedPath = URL(fileURLWithPath: item.outputPath)
        try FileManager.default.createDirectory(
            at: expectedPath.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("complete-video".utf8).write(to: expectedPath)

        await engine.setStatus(
            TorrentStatus(
                id: torrentID,
                infoHash: hash,
                name: "Fake",
                state: "live",
                paused: false,
                finished: true,
                progressBytes: 1_000,
                totalBytes: 1_000,
                uploadedBytes: 0,
                downloadSpeedBps: 0,
                uploadSpeedBps: 0,
                livePeers: 4,
                seenPeers: 8,
                error: nil,
                outputFolder: expectedPath.deletingLastPathComponent().path,
                files: [file]
            )
        )

        let completed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed, "Polling should mark the Download completed")

        let finalItem = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(finalItem.state, .completed)
        XCTAssertNotNil(finalItem.completedAt)
        XCTAssertEqual(finalItem.downloadedBytes, 1_000)
        XCTAssertEqual(finalItem.totalBytes, 1_000)
        XCTAssertNil(manager.liveTransferStats[item.id])

        let removals = await engine.removals
        let stopSeeding = removals.last
        XCTAssertEqual(stopSeeding?.torrentID, torrentID)
        XCTAssertEqual(stopSeeding?.deleteFiles, false)
        let managed = try await engine.list()
        XCTAssertTrue(managed.isEmpty, "Completed torrents must stop seeding immediately")

        XCTAssertFalse(keepAlive.hasActiveDownloads)
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertGreaterThanOrEqual(driver.stopCount, 1)
        XCTAssertNotNil(profileManager.downloads.first(where: { $0.id == item.id })?.completedAt)

        let playbackURL = manager.localPlaybackURL(
            titleID: "tmdb:1396",
            episodeID: "tmdb:1396:s1e1"
        )
        XCTAssertEqual(playbackURL, expectedPath)
        XCTAssertNil(manager.localPlaybackURL(titleID: "tmdb:1396", episodeID: nil))

        let localStreams = manager.localStreams(
            for: "tmdb:1396",
            episodeID: "tmdb:1396:s1e1"
        )
        XCTAssertEqual(localStreams.count, 1)
        XCTAssertEqual(localStreams.first?.source, .direct(url: expectedPath))
        XCTAssertEqual(localStreams.first?.providerID, "download:\(item.id)")
    }

    func testPauseResumeAndDeleteControls() async throws {
        let downloadsDirectory = try makeDirectory("downloads")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)
        ])
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let (profileManager, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        let hash = String(repeating: "c", count: 40)

        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:1",
            displayName: "Movie"
        )
        let addedTorrents = await engine.addedTorrents
        let torrentID = try XCTUnwrap(addedTorrents.first?.torrentID)
        XCTAssertTrue(keepAlive.isActive)

        try await manager.pause(id: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .paused)
        let pausedIDs = await engine.pausedTorrentIDs
        XCTAssertEqual(pausedIDs, [torrentID])
        XCTAssertFalse(keepAlive.hasActiveDownloads)
        XCTAssertFalse(keepAlive.isActive)

        try await manager.resume(id: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .downloading)
        let resumedIDs = await engine.resumedTorrentIDs
        XCTAssertEqual(resumedIDs, [torrentID])
        XCTAssertTrue(keepAlive.hasActiveDownloads)
        XCTAssertTrue(keepAlive.isActive)

        let itemDirectory = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: itemDirectory,
            withIntermediateDirectories: true
        )
        try Data("partial".utf8).write(
            to: itemDirectory.appendingPathComponent("Movie.mkv")
        )

        try await manager.delete(id: item.id)
        let removals = await engine.removals
        XCTAssertTrue(removals.contains { $0.torrentID == torrentID && $0.deleteFiles == true })
        XCTAssertTrue(manager.downloads.isEmpty)
        XCTAssertTrue(profileManager.downloads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: itemDirectory.path))
        XCTAssertFalse(keepAlive.hasActiveDownloads)
        XCTAssertFalse(keepAlive.isActive)

        do {
            try await manager.delete(id: "does-not-exist")
            XCTFail("Deleting a missing Download should throw")
        } catch let error as DownloadManagerError {
            XCTAssertEqual(error, .downloadNotFound("does-not-exist"))
        }
    }

    func testDirectDownloadCompletesWritesFileAndSupportsOfflinePlayback() async throws {
        let downloadsDirectory = try makeDirectory("downloads-direct")
        let engine = FakeTorrentEngine()
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let transport = FakeDirectDownloadTransport()
        let (profileManager, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            directTransport: transport,
            pollInterval: 1.0
        )

        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie.mp4")!,
            titleID: "tmdb:9",
            displayName: "Movie 1080p.mp4",
            headers: ["X-Token": "secret"]
        )
        XCTAssertEqual(item.state, .downloading)
        XCTAssertFalse(keepAlive.isActive, "Direct Downloads must not use the silent audio keep-alive")
        let call = try XCTUnwrap(transport.startCalls.first)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/movie.mp4")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-Token"), "secret")

        let payload = Data("video-bytes".utf8)
        await transport.emitProgress(itemID: item.id, downloadedBytes: 5, totalBytes: 11)
        let progressed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.downloadedBytes == 5
        }
        XCTAssertTrue(progressed, "Live progress should reach the Download row")
        await transport.complete(itemID: item.id, data: payload, fileName: "movie.mp4")
        let completed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed, "Direct HTTP Download should complete")

        let finalItem = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(finalItem.state, .completed)
        XCTAssertNotNil(finalItem.completedAt)
        XCTAssertEqual(finalItem.downloadedBytes, Int64(payload.count))
        XCTAssertEqual(finalItem.totalBytes, Int64(payload.count))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalItem.outputPath)), payload)
        XCTAssertFalse(keepAlive.isActive)

        let playbackURL = manager.localPlaybackURL(titleID: "tmdb:9", episodeID: nil)
        XCTAssertEqual(playbackURL, URL(fileURLWithPath: finalItem.outputPath))
        XCTAssertNotNil(profileManager.downloads.first(where: { $0.id == item.id }))

        try await manager.delete(id: item.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalItem.outputPath))
        XCTAssertTrue(profileManager.downloads.isEmpty)
    }

    func testPausedCachedStreamPromotionStopsPausedTorrentAndMovesBytes() async throws {
        let cacheDirectory = try makeDirectory("cache-paused")
        let downloadsDirectory = try makeDirectory("downloads-paused")
        let engine = FakeTorrentEngine()
        await engine.setSuspendPausesTorrent(true)
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 50_000_000)
        await engine.configure(files: [file])
        let storeDirectory = try makeDirectory("store-paused")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let cache = StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: cacheDirectory
        )
        let hash = String(repeating: "d", count: 40)
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-paused", infoHash: hash),
            titleID: "tmdb:551",
            episodeID: nil,
            infoHashOverride: nil
        )
        let cachedFile = URL(fileURLWithPath: prepared.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("Movie.mkv")
        try Data("cached-paused-bytes".utf8).write(to: cachedFile)

        // Closing playback leaves the torrent paused in the session.
        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hash)
        let pausedList = try await engine.list()
        XCTAssertEqual(pausedList.count, 1)
        XCTAssertTrue(pausedList[0].paused)
        let removalsBeforePromotion = await engine.removals
        XCTAssertTrue(removalsBeforePromotion.isEmpty)

        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:551",
            displayName: "Movie"
        )
        XCTAssertTrue(profileManager.streamCache.isEmpty)
        let outputDirectory = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent()
        let promotedFile = outputDirectory.appendingPathComponent("Movie.mkv")
        XCTAssertEqual(try Data(contentsOf: promotedFile), Data("cached-paused-bytes".utf8))
        let removals = await engine.removals
        XCTAssertTrue(
            removals.contains { $0.torrentID == prepared.torrentID && $0.deleteFiles == false },
            "Promotion must remove the paused cached torrent"
        )
        let added = await engine.addedTorrents
        XCTAssertEqual(added.count, 2)
        XCTAssertEqual(item.state, .downloading)
        try await manager.delete(id: item.id)
        XCTAssertTrue(profileManager.downloads.isEmpty)
    }

    func testRestoredPausedDownloadResumesThenPausesAndDeletes() async throws {
        let downloadsDirectory = try makeDirectory("downloads-restored")
        let storeDirectory = try makeDirectory("store-restored")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let firstEngine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)
        await firstEngine.configure(files: [file])
        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let firstManager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: firstEngine,
            backgroundKeepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        let hash = String(repeating: "e", count: 40)
        let item = try await firstManager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:552",
            displayName: "Movie"
        )
        try await firstManager.pause(id: item.id)
        let itemDirectory = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: itemDirectory.appendingPathComponent("Movie.mkv"))

        // New app run: no in-memory mapping, but the engine restored the
        // torrent paused from disk.
        let secondEngine = FakeTorrentEngine()
        await secondEngine.configure(files: [file])
        let restoredOnSecond = await secondEngine.simulateRestoredTorrent(
            infoHash: hash,
            outputDirectory: itemDirectory.path,
            files: [file]
        )
        let secondManager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: secondEngine,
            backgroundKeepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )

        try await secondManager.resume(id: item.id)
        let resumed = try XCTUnwrap(secondManager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(resumed.state, .downloading)
        let resumedIDs = await secondEngine.resumedTorrentIDs
        XCTAssertEqual(resumedIDs, [restoredOnSecond.id])
        let addedTorrents = await secondEngine.addedTorrents
        XCTAssertTrue(addedTorrents.isEmpty, "Restored torrent should be reused, not re-added")

        try await secondManager.pause(id: item.id)
        XCTAssertEqual(secondManager.downloads.first(where: { $0.id == item.id })?.state, .paused)
        let pausedIDs = await secondEngine.pausedTorrentIDs
        XCTAssertEqual(pausedIDs, [restoredOnSecond.id])

        try await secondManager.delete(id: item.id)
        let removals = await secondEngine.removals
        XCTAssertTrue(removals.contains { $0.torrentID == restoredOnSecond.id && $0.deleteFiles == true })
        XCTAssertTrue(secondManager.downloads.isEmpty)
        XCTAssertTrue(profileManager.downloads.isEmpty)
    }

    func testDeleteRestoredPausedDownloadWithoutMapping() async throws {
        let downloadsDirectory = try makeDirectory("downloads-restored-delete")
        let storeDirectory = try makeDirectory("store-restored-delete")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let hash = String(repeating: "f", count: 40)
        let item = DownloadItem(
            titleID: "tmdb:553",
            displayName: "Movie",
            infoHash: hash,
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            fileIndex: 0,
            outputPath: downloadsDirectory.appendingPathComponent("movie/Movie.mkv").path,
            totalBytes: 2_000,
            state: .paused
        )
        try await profileManager.upsertDownload(item)
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)
        await engine.configure(files: [file])
        let restored = await engine.simulateRestoredTorrent(
            infoHash: hash,
            outputDirectory: downloadsDirectory.appendingPathComponent("movie").path,
            files: [file]
        )
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        try await manager.delete(id: item.id)
        let removals = await engine.removals
        XCTAssertTrue(removals.contains { $0.torrentID == restored.id && $0.deleteFiles == true })
        XCTAssertTrue(profileManager.downloads.isEmpty)
    }

    func testTrackerDefaultsAppliedToBareMagnetsAndExistingTrackersPreserved() async throws {
        let downloadsDirectory = try makeDirectory("downloads-trackers")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [TorrentFile(index: 0, name: "Movie.mkv", length: 1_000)])
        let (_, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true),
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        let hashA = String(repeating: "1", count: 40)
        _ = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hashA)",
            infoHash: hashA,
            titleID: "tmdb:600",
            displayName: "Bare"
        )
        let addedA = await engine.addedTorrents
        let magnetA = try XCTUnwrap(addedA.last?.magnetURI)
        XCTAssertTrue(magnetA.hasPrefix("magnet:?xt=urn:btih:\(hashA)&tr="), magnetA)
        let encodedFirst = TorrentMagnet.defaultPublicTrackers[0]
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
        XCTAssertTrue(magnetA.contains("tr=\(encodedFirst!)"), magnetA)

        let hashB = String(repeating: "2", count: 40)
        let privateMagnet = "magnet:?xt=urn:btih:\(hashB)&tr=https%3A%2F%2Fprivate.example%2Fannounce"
        _ = try await manager.enqueueTorrentDownload(
            magnetURI: privateMagnet,
            infoHash: hashB,
            titleID: "tmdb:601",
            displayName: "Private"
        )
        let addedB = await engine.addedTorrents
        XCTAssertEqual(addedB.last?.magnetURI, privateMagnet)
    }
    func testEnqueueReconcilesSameInfoHashTorrentInDifferentFolder() async throws {
        let cacheDirectory = try makeDirectory("cache-reconcile-enqueue")
        let downloadsDirectory = try makeDirectory("downloads-reconcile-enqueue")
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)
        await engine.configure(files: [file])
        let keepAlive = BackgroundDownloadKeepAlive(
            driver: SpySilentAudioDriver(),
            isEnabled: true
        )
        let (_, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        let hash = String(repeating: "7", count: 40)
        let oldFile = cacheDirectory.appendingPathComponent("Movie.mkv")
        try Data("cache-copy".utf8).write(to: oldFile)
        let existing = try await engine.addMagnet(
            "magnet:?xt=urn:btih:\(hash)",
            outputDirectory: cacheDirectory.path,
            paused: true
        )

        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:700",
            displayName: "Movie"
        )
        let outputDirectory = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent()
        let managed = try await engine.list()
        XCTAssertEqual(managed.count, 1)
        XCTAssertEqual(managed[0].outputFolder, outputDirectory.path)
        let added = await engine.addedTorrents
        XCTAssertEqual(added.last?.outputDirectory, outputDirectory.path)
        let removals = await engine.removals
        XCTAssertTrue(
            removals.contains { $0.torrentID == existing.id && $0.deleteFiles == false }
        )
        XCTAssertEqual(try Data(contentsOf: oldFile), Data("cache-copy".utf8))
        try await manager.delete(id: item.id)
    }

    func testResumeRestoredPausedDownloadReconcilesWrongFolder() async throws {
        let cacheDirectory = try makeDirectory("cache-reconcile-resume")
        let downloadsDirectory = try makeDirectory("downloads-reconcile-resume")
        let storeDirectory = try makeDirectory("store-reconcile-resume")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let hash = String(repeating: "8", count: 40)
        let itemID = "tmdb:701:Movie"
        let expectedDirectory = downloadsDirectory.appendingPathComponent("tmdb_701_Movie")
        let item = DownloadItem(
            id: itemID,
            titleID: "tmdb:701",
            displayName: "Movie",
            infoHash: hash,
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            fileIndex: 0,
            outputPath: expectedDirectory.appendingPathComponent("Movie.mkv").path,
            totalBytes: 2_000,
            state: .paused
        )
        try await profileManager.upsertDownload(item)

        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)
        await engine.configure(files: [file])
        let oldFile = cacheDirectory.appendingPathComponent("Movie.mkv")
        try Data("wrong-folder".utf8).write(to: oldFile)
        let existing = try await engine.addMagnet(
            "magnet:?xt=urn:btih:\(hash)",
            outputDirectory: cacheDirectory.path,
            paused: true
        )
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )

        try await manager.resume(id: itemID)
        let resumed = try XCTUnwrap(manager.downloads.first(where: { $0.id == itemID }))
        XCTAssertEqual(resumed.state, .downloading)
        let managed = try await engine.list()
        XCTAssertEqual(managed.count, 1)
        XCTAssertEqual(managed[0].outputFolder, expectedDirectory.path)
        let removals = await engine.removals
        XCTAssertTrue(
            removals.contains { $0.torrentID == existing.id && $0.deleteFiles == false }
        )
        XCTAssertEqual(try Data(contentsOf: oldFile), Data("wrong-folder".utf8))
        try await manager.delete(id: itemID)
    }

    func testPauseAndDeleteDoNotTouchSameHashTorrentInDifferentFolder() async throws {
        let cacheDirectory = try makeDirectory("cache-wrong-pause")
        let downloadsDirectory = try makeDirectory("downloads-wrong-pause")
        let storeDirectory = try makeDirectory("store-wrong-pause")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let hash = String(repeating: "9", count: 40)
        let item = DownloadItem(
            titleID: "tmdb:702",
            displayName: "Movie",
            infoHash: hash,
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            fileIndex: 0,
            outputPath: downloadsDirectory.appendingPathComponent("tmdb_702_Movie/Movie.mkv").path,
            totalBytes: 2_000,
            state: .downloading
        )
        try await profileManager.upsertDownload(item)
        let engine = FakeTorrentEngine()
        await engine.configure(files: [TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)])
        let existing = try await engine.addMagnet(
            "magnet:?xt=urn:btih:\(hash)",
            outputDirectory: cacheDirectory.path,
            paused: false
        )
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )

        try await manager.pause(id: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .paused)
        let pausedIDs = await engine.pausedTorrentIDs
        XCTAssertFalse(pausedIDs.contains(existing.id))
        let stillLive = try await engine.status(torrentID: existing.id)
        XCTAssertFalse(stillLive.paused)

        try await manager.delete(id: item.id)
        let removals = await engine.removals
        XCTAssertFalse(removals.contains { $0.torrentID == existing.id })
        let remaining = try await engine.list()
        XCTAssertTrue(remaining.contains { $0.id == existing.id })
    }

    func testResumeInitializingTorrentStaysDownloading() async throws {
        let downloadsDirectory = try makeDirectory("downloads-init-resume")
        let storeDirectory = try makeDirectory("store-init-resume")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let hash = String(repeating: "a", count: 40)
        let itemID = "tmdb:703:Movie"
        let expectedDirectory = downloadsDirectory.appendingPathComponent("tmdb_703_Movie")
        let item = DownloadItem(
            id: itemID,
            titleID: "tmdb:703",
            displayName: "Movie",
            infoHash: hash,
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            fileIndex: 0,
            outputPath: expectedDirectory.appendingPathComponent("Movie.mkv").path,
            totalBytes: 2_000,
            state: .paused
        )
        try await profileManager.upsertDownload(item)
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)
        await engine.configure(files: [file])
        let restored = await engine.simulateRestoredTorrent(
            infoHash: hash,
            outputDirectory: expectedDirectory.path,
            files: [file]
        )
        var initializing = restored
        initializing.state = "initializing"
        initializing.paused = true
        await engine.setStatus(initializing)
        await engine.setResumePreservesInitializing(true)
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )

        try await manager.resume(id: itemID)
        let resumed = try XCTUnwrap(manager.downloads.first(where: { $0.id == itemID }))
        XCTAssertEqual(resumed.state, .downloading)
        XCTAssertNotNil(manager.liveTransferStats[itemID])
        try await manager.pause(id: itemID)
    }

    func testRestoredCompletedDownloadResolvesFileUnderCurrentDownloadsDirectory() async throws {
        let downloadsDirectory = try makeDirectory("downloads-current-container")
        let storeDirectory = try makeDirectory("store-current-container")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let itemID = "tmdb:704:Movie"
        let currentDirectory = downloadsDirectory.appendingPathComponent("tmdb_704_Movie")
        try FileManager.default.createDirectory(at: currentDirectory, withIntermediateDirectories: true)
        let currentFile = currentDirectory.appendingPathComponent("Movie.mkv")
        try Data("video".utf8).write(to: currentFile)
        let item = DownloadItem(
            id: itemID,
            titleID: "tmdb:704",
            displayName: "Movie",
            outputPath: "/var/mobile/Containers/Data/Application/OLD-UUID/Library/Application Support/Vesper/Downloads/tmdb_704_Movie/Movie.mkv",
            totalBytes: 5,
            state: .completed,
            completedAt: Date()
        )
        try await profileManager.upsertDownload(item)
        let engine = FakeTorrentEngine()
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0
        )
        XCTAssertEqual(
            manager.localPlaybackURL(titleID: "tmdb:704", episodeID: nil)?.standardizedFileURL,
            currentFile.standardizedFileURL
        )
        try await manager.delete(id: itemID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: currentFile.path))
    }

    func testRecoverAfterEngineRestartRebuildsMapsAndResumesDownloadingItems() async throws {
        let engine = FakeTorrentEngine()
        await engine.configure(
            files: [TorrentFile(index: 0, name: "Movie.mkv", length: 1_000)],
            progressBytes: 100
        )
        let downloadsDirectory = try makeDirectory("downloads")
        let keepAlive = BackgroundDownloadKeepAlive(
            driver: SpySilentAudioDriver(),
            isEnabled: true
        )
        let (_, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 60
        )
        let hash = String(repeating: "e", count: 40)
        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:1",
            displayName: "Movie"
        )
        XCTAssertEqual(item.state, .downloading)
        let oldStatus = try requireValue(await engine.currentStatus(id: 1))
        XCTAssertEqual(oldStatus.id, 1)

        await engine.simulateRestartPreservingTorrents()
        let restored = try requireValue(await engine.list().first)
        XCTAssertNotEqual(restored.id, 1)
        XCTAssertTrue(restored.paused)

        await manager.recoverAfterEngineRestart()

        let resumed = await engine.resumedTorrentIDs
        XCTAssertEqual(resumed, [restored.id], "restored paused torrent must be resumed")
        let resumedStatus = try requireValue(await engine.currentStatus(id: restored.id))
        XCTAssertFalse(resumedStatus.paused)
        XCTAssertEqual(manager.downloads.first { $0.id == item.id }?.state, .downloading)

        var progressed = resumedStatus
        progressed.progressBytes = 750
        progressed.downloadSpeedBps = 2_048
        await engine.setStatus(progressed)
        await manager.refresh()
        XCTAssertEqual(manager.downloads.first { $0.id == item.id }?.downloadedBytes, 750)
        XCTAssertEqual(manager.liveTransferStats[item.id]?.downloadSpeedBps, 2_048)

        // A paused Download must stay paused across another restart.
        try await manager.pause(id: item.id)
        await engine.simulateRestartPreservingTorrents()
        let reissued = try requireValue(await engine.list().first)
        XCTAssertFalse(manager.downloads.first { $0.id == item.id }?.state == .downloading)
        let resumedBefore = await engine.resumedTorrentIDs
        await manager.recoverAfterEngineRestart()
        let resumedAfter = await engine.resumedTorrentIDs
        XCTAssertEqual(resumedAfter, resumedBefore, "paused Downloads must not resume")
        let pausedStatus = try requireValue(await engine.currentStatus(id: reissued.id))
        XCTAssertTrue(pausedStatus.paused)
    }

    func testResumeChecksEngineHealthAndUsesRestoredTorrentID() async throws {
        let engine = FakeTorrentEngine()
        await engine.configure(files: [TorrentFile(index: 0, name: "Movie.mkv", length: 1_000)])
        let downloadsDirectory = try makeDirectory("downloads-resume")
        let keepAlive = BackgroundDownloadKeepAlive(
            driver: SpySilentAudioDriver(),
            isEnabled: true
        )
        let (_, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 60
        )
        let hash = String(repeating: "f", count: 40)
        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:2",
            displayName: "Movie"
        )
        let enqueueHealthCalls = await engine.healthCheckCalls
        XCTAssertGreaterThanOrEqual(enqueueHealthCalls, 1, "starting a torrent must check engine health")
        try await manager.pause(id: item.id)

        await engine.simulateRestartPreservingTorrents()
        let restored = try requireValue(await engine.list().first)
        XCTAssertNotEqual(restored.id, 1)
        await engine.enqueueHealthResults([.restarted])

        try await manager.resume(id: item.id)

        let resumed = await engine.resumedTorrentIDs
        XCTAssertEqual(resumed, [restored.id])
        XCTAssertEqual(manager.downloads.first { $0.id == item.id }?.state, .downloading)
        let status = try requireValue(await engine.currentStatus(id: restored.id))
        XCTAssertFalse(status.paused)
    }

}
