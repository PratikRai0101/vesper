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
        session: URLSession = .shared,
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
            session: session,
            downloadsDirectory: downloadsDirectory,
            pollInterval: pollInterval
        )
        return (profileManager, manager)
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
        XCTAssertEqual(addedTorrents.last?.magnetURI, "magnet:?xt=urn:btih:\(hash)")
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
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.absoluteString, "https://cdn.example.com/movie.mp4")
            XCTAssertEqual(request.header("X-Token"), "secret")
            return MockURLProtocol.Stub(
                statusCode: 200,
                headers: ["Content-Type": "video/mp4", "Content-Length": "11"],
                body: Data("video-bytes".utf8)
            )
        }

        let downloadsDirectory = try makeDirectory("downloads-direct")
        let engine = FakeTorrentEngine()
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let (profileManager, manager) = try await makeDownloadManager(
            engine: engine,
            keepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory,
            session: MockURLProtocol.makeSession(),
            pollInterval: 1.0
        )

        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie.mp4")!,
            titleID: "tmdb:9",
            displayName: "Movie 1080p.mp4",
            headers: ["X-Token": "secret"]
        )
        XCTAssertEqual(item.state, .downloading)
        XCTAssertTrue(keepAlive.isActive)

        let completed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed, "Direct HTTP Download should complete")

        let finalItem = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(finalItem.state, .completed)
        XCTAssertNotNil(finalItem.completedAt)
        XCTAssertEqual(finalItem.downloadedBytes, Int64(Data("video-bytes".utf8).count))
        XCTAssertEqual(finalItem.totalBytes, Int64(Data("video-bytes".utf8).count))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: finalItem.outputPath)), Data("video-bytes".utf8))
        XCTAssertFalse(keepAlive.isActive)

        let playbackURL = manager.localPlaybackURL(titleID: "tmdb:9", episodeID: nil)
        XCTAssertEqual(playbackURL, URL(fileURLWithPath: finalItem.outputPath))
        XCTAssertNotNil(profileManager.downloads.first(where: { $0.id == item.id }))

        try await manager.delete(id: item.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalItem.outputPath))
        XCTAssertTrue(profileManager.downloads.isEmpty)
    }
}
