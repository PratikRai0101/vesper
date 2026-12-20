import XCTest
@testable import Vesper

@MainActor
final class StreamCacheManagerTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() async throws {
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

    private func hexHash(_ character: Character) -> String {
        String(repeating: String(character), count: 40)
    }

    private func makeManager(
        engine: TorrentEngineProtocol,
        cacheDirectory: URL,
        measureDirectory: @escaping (URL) -> Int64 = StreamCacheManager.allocatedSize(of:),
        selectionRetryDelay: Duration = .seconds(3)
    ) async throws -> (ProfileManager, StreamCacheManager) {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let cache = StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: cacheDirectory,
            measureDirectory: measureDirectory,
            selectionRetryDelay: selectionRetryDelay
        )
        return (profileManager, cache)
    }

    func testPrepareStreamReusesCachedDirectoryAndRefreshesLastAccessedAt() async throws {
        let cacheDirectory = try makeDirectory("cache")
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 500_000_000)
        await engine.configure(files: [file])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )

        let hash = hexHash("a")
        let stream = TorrentTestSupport.torrentStream(
            id: "addon:torrent:1",
            infoHash: hash,
            fileIndex: nil,
            fileName: nil,
            quality: "1080p"
        )

        let first = try await cache.prepareStream(
            stream: stream,
            titleID: "tmdb:550",
            episodeID: nil,
            infoHashOverride: nil
        )
        XCTAssertEqual(first.torrentID, 1)
        XCTAssertEqual(first.fileIndex, 0)
        XCTAssertEqual(first.infoHash, hash)
        XCTAssertEqual(first.fileName, "Movie.2024.1080p.mkv")
        XCTAssertEqual(first.fileSizeBytes, 500_000_000)
        XCTAssertEqual(
            first.streamURL.absoluteString,
            "http://127.0.0.1:45678/torrents/1/stream/0"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: first.cacheDirectoryPath)
        )
        XCTAssertEqual(profileManager.streamCache.count, 1)
        let initialAddCount = await engine.addedTorrents.count
        XCTAssertEqual(initialAddCount, 1)

        let markerURL = URL(fileURLWithPath: first.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("Movie.2024.1080p.mkv")
        try Data("buffered-bytes".utf8).write(to: markerURL)

        let oldDate = Date(timeIntervalSince1970: 1_000)
        var entry = try XCTUnwrap(profileManager.streamCache.first)
        entry.lastAccessedAt = oldDate
        try await profileManager.upsertStreamCacheEntry(entry)

        let second = try await cache.prepareStream(
            stream: stream,
            titleID: "tmdb:550",
            episodeID: nil,
            infoHashOverride: nil
        )
        XCTAssertEqual(second.torrentID, first.torrentID)
        XCTAssertEqual(second.cacheDirectoryPath, first.cacheDirectoryPath)
        XCTAssertEqual(second.streamURL, first.streamURL)
        XCTAssertEqual(profileManager.streamCache.count, 1)
        let refreshed = try XCTUnwrap(profileManager.streamCache.first)
        XCTAssertEqual(refreshed.directoryPath, first.cacheDirectoryPath)
        XCTAssertGreaterThan(refreshed.lastAccessedAt, oldDate)
        XCTAssertEqual(
            try Data(contentsOf: markerURL),
            Data("buffered-bytes".utf8)
        )
        let reusedAddCount = await engine.addedTorrents.count
        XCTAssertEqual(reusedAddCount, 1, "Cached torrent should not be re-added")
        let resumedIDs = await engine.resumedTorrentIDs
        XCTAssertEqual(resumedIDs, [], "Live cached torrent should not need resume")
    }

    func testPrepareStreamAcceptsInfoHashOverrideAndRejectsDirectStreams() async throws {
        let cacheDirectory = try makeDirectory("cache-override")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 123_456)
        ])
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)

        let hash = hexHash("b")
        let streamWithoutHash = Vesper.Stream(
            id: "addon:no-hash",
            source: .torrent(
                magnetURI: "magnet:?xt=urn:btih:\(hash)",
                infoHash: nil,
                fileIndex: nil,
                fileName: nil
            )
        )
        let prepared = try await cache.prepareStream(
            stream: streamWithoutHash,
            titleID: "tmdb:1",
            episodeID: nil,
            infoHashOverride: hash.uppercased()
        )
        XCTAssertEqual(prepared.infoHash, hash)
        XCTAssertEqual(prepared.fileIndex, 0)

        let direct = Vesper.Stream(
            id: "addon:direct",
            source: .direct(url: URL(string: "https://cdn.example.com/movie.mkv")!)
        )
        do {
            _ = try await cache.prepareStream(
                stream: direct,
                titleID: "tmdb:1",
                episodeID: nil,
                infoHashOverride: nil
            )
            XCTFail("Direct streams cannot be prepared in the Stream Cache")
        } catch let error as StreamCacheError {
            XCTAssertEqual(error, .notATorrentStream)
        }
    }

    func testLRUEvictionRespectsCapAndProtectsPinnedStreams() async throws {
        let cacheDirectory = try makeDirectory("cache-lru")
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "video.mkv", length: 400_000_000)
        await engine.configure(files: [file])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory,
            measureDirectory: { $0.lastPathComponent.hasPrefix("d") ? 800_000_000 : 400_000_000 }
        )
        try await profileManager.updateSettings(AppSettings(streamCacheLimitGB: 1))

        let hashA = hexHash("a")
        let hashB = hexHash("b")
        let hashC = hexHash("c")
        let hashD = hexHash("d")

        func stream(_ hash: String) -> Vesper.Stream {
            TorrentTestSupport.torrentStream(id: "stream-\(hash)", infoHash: hash)
        }

        let preparedA = try await cache.prepareStream(
            stream: stream(hashA), titleID: "tmdb:1", episodeID: nil, infoHashOverride: nil
        )
        await cache.stopStreamingSession(torrentID: preparedA.torrentID, infoHash: hashA)

        let preparedB = try await cache.prepareStream(
            stream: stream(hashB), titleID: "tmdb:2", episodeID: nil, infoHashOverride: nil
        )
        await cache.stopStreamingSession(torrentID: preparedB.torrentID, infoHash: hashB)

        // Make A older than B for deterministic LRU order.
        var entryA = try XCTUnwrap(profileManager.streamCache.first(where: { $0.infoHash == hashA }))
        entryA.lastAccessedAt = Date(timeIntervalSince1970: 1_000)
        try await profileManager.upsertStreamCacheEntry(entryA)
        var entryB = try XCTUnwrap(profileManager.streamCache.first(where: { $0.infoHash == hashB }))
        entryB.lastAccessedAt = Date(timeIntervalSince1970: 2_000)
        try await profileManager.upsertStreamCacheEntry(entryB)

        // C is active/pinned: total 1.2 GB exceeds the 1 GB cap, so A is evicted.
        let preparedC = try await cache.prepareStream(
            stream: stream(hashC), titleID: "tmdb:3", episodeID: nil, infoHashOverride: nil
        )
        let remainingAfterC = Set(profileManager.streamCache.map(\.infoHash))
        XCTAssertEqual(remainingAfterC, [hashB, hashC])
        XCTAssertFalse(FileManager.default.fileExists(atPath: preparedA.cacheDirectoryPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: preparedB.cacheDirectoryPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: preparedC.cacheDirectoryPath))
        XCTAssertEqual(cache.totalCacheBytes(), 800_000_000)
        let removedEvictedTorrent = await engine.removals.contains {
            $0.torrentID == preparedA.torrentID && !$0.deleteFiles
        }
        XCTAssertTrue(
            removedEvictedTorrent,
            "Eviction should stop the evicted torrent without deleting cached data"
        )

        // D (800 MB) is also pinned. B is the only unpinned candidate; once B
        // is evicted the cache is still over cap (C + D = 1.2 GB), but both
        // remaining streams are active and must be protected.
        let bigFile = TorrentFile(index: 0, name: "video.mkv", length: 800_000_000)
        await engine.configure(files: [bigFile])
        _ = try await cache.prepareStream(
            stream: stream(hashD), titleID: "tmdb:4", episodeID: nil, infoHashOverride: nil
        )

        let remainingAfterD = Set(profileManager.streamCache.map(\.infoHash))
        XCTAssertEqual(remainingAfterD, [hashC, hashD])
        XCTAssertFalse(FileManager.default.fileExists(atPath: preparedB.cacheDirectoryPath))
        XCTAssertEqual(cache.totalCacheBytes(), 1_200_000_000)
    }

    func testPartlyDownloadedSeasonPackCountsOnlyWhatIsOnDisk() async throws {
        let cacheDirectory = try makeDirectory("cache-sparse")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 5_000_000_000)
        ])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        try await profileManager.updateSettings(AppSettings(streamCacheLimitGB: 1))

        let pack = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "pack", infoHash: hexHash("a")),
            titleID: "tmdb:1", episodeID: nil, infoHashOverride: nil
        )
        let packFile = URL(fileURLWithPath: pack.cacheDirectoryPath)
            .appendingPathComponent("video.mkv")
        XCTAssertTrue(FileManager.default.createFile(atPath: packFile.path, contents: nil))
        let handle = try FileHandle(forWritingTo: packFile)
        try handle.truncate(atOffset: 5_000_000_000)
        try handle.close()
        await cache.stopStreamingSession(torrentID: pack.torrentID, infoHash: hexHash("a"))

        XCTAssertLessThan(cache.totalCacheBytes(), 10_000_000)

        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 100_000_000)
        ])
        _ = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "next", infoHash: hexHash("b")),
            titleID: "tmdb:2", episodeID: nil, infoHashOverride: nil
        )
        XCTAssertEqual(
            Set(profileManager.streamCache.map(\.infoHash)), [hexHash("a"), hexHash("b")]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: packFile.path))
    }

    private func makeCacheFolder(_ name: String, in cacheDirectory: URL) throws -> URL {
        let folder = cacheDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("bytes".utf8).write(to: folder.appendingPathComponent("video.mkv"))
        return folder
    }

    func testOrphanCleanupRemovesOnlyFoldersNothingUses() async throws {
        let cacheDirectory = try makeDirectory("cache-orphans")
        let engine = FakeTorrentEngine()
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        let kept = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "kept", infoHash: hexHash("a")),
            titleID: "tmdb:1", episodeID: nil, infoHashOverride: nil
        )
        await cache.stopStreamingSession(torrentID: kept.torrentID, infoHash: hexHash("a"))

        let orphan = try makeCacheFolder(hexHash("b"), in: cacheDirectory)
        let pausedOrphan = try makeCacheFolder(hexHash("c"), in: cacheDirectory)
        let running = try makeCacheFolder(hexHash("d"), in: cacheDirectory)
        let downloadFolder = try makeCacheFolder(hexHash("e"), in: cacheDirectory)
        let unrelated = try makeCacheFolder("notes", in: cacheDirectory)
        let leftover = try makeCacheFolder(".trash-old", in: cacheDirectory)
        // Without a running engine nobody knows what is in use.
        await engine.stop()
        await cache.cleanUpOrphanedDirectories()
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))

        _ = try await engine.start()
        let pausedTorrent = try await engine.addMagnet(
            "magnet:?xt=urn:btih:\(hexHash("c"))",
            outputDirectory: pausedOrphan.path, paused: true
        )
        _ = try await engine.addMagnet(
            "magnet:?xt=urn:btih:\(hexHash("d"))",
            outputDirectory: running.path, paused: false
        )
        try await profileManager.upsertDownload(DownloadItem(
            id: "download", titleID: "tmdb:9", displayName: "Download",
            infoHash: hexHash("e"), outputPath: downloadFolder.path, state: .paused
        ))

        await cache.cleanUpOrphanedDirectories()

        let left = Set(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path))
        XCTAssertEqual(
            left, [hexHash("a"), hexHash("d"), hexHash("e"), unrelated.lastPathComponent]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        let removals = await engine.removals
        XCTAssertTrue(removals.contains { $0.torrentID == pausedTorrent.id && !$0.deleteFiles })
    }

    func testFailedMagnetLeavesNoEmptyFolder() async throws {
        let cacheDirectory = try makeDirectory("cache-failed-add")
        let engine = FakeTorrentEngine()
        await engine.setAddFailure(TorrentEngineError.operationFailed("no peers"))
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)
        do {
            _ = try await cache.prepareStream(
                stream: TorrentTestSupport.torrentStream(id: "dead", infoHash: hexHash("a")),
                titleID: "tmdb:1", episodeID: nil, infoHashOverride: nil
            )
            XCTFail("Adding the magnet should fail")
        } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path), [])
    }

    func testStopStreamingSessionStopsSeedingWhilePreservingCache() async throws {
        let cacheDirectory = try makeDirectory("cache-stop")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 100_000_000)
        ])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        let hash = hexHash("e")
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-e", infoHash: hash),
            titleID: "tmdb:5",
            episodeID: nil,
            infoHashOverride: nil
        )

        let marker = URL(fileURLWithPath: prepared.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("video.mkv")
        try Data("keep-me".utf8).write(to: marker)

        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hash)

        let removals = await engine.removals
        XCTAssertEqual(removals.count, 1)
        XCTAssertEqual(removals.first?.torrentID, prepared.torrentID)
        XCTAssertEqual(removals.first?.deleteFiles, false)
        let managed = try await engine.list()
        XCTAssertTrue(managed.isEmpty, "Stopping playback must end seeding immediately")
        XCTAssertEqual(profileManager.streamCache.count, 1)
        XCTAssertEqual(profileManager.streamCache.first?.infoHash, hash)
        XCTAssertEqual(try Data(contentsOf: marker), Data("keep-me".utf8))
        XCTAssertGreaterThan(cache.totalCacheBytes(), 0)
    }

    func testExtractCachedDirectoryAndClearAllCache() async throws {
        let cacheDirectory = try makeDirectory("cache-extract")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 10_000_000)
        ])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        let hash = hexHash("f")
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-f", infoHash: hash),
            titleID: "tmdb:6",
            episodeID: nil,
            infoHashOverride: nil
        )
        let marker = URL(fileURLWithPath: prepared.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("video.mkv")
        try Data("buffered".utf8).write(to: marker)

        let extracted = try await cache.extractCachedDirectoryForDownload(infoHash: hash.uppercased())
        XCTAssertEqual(extracted, URL(fileURLWithPath: prepared.cacheDirectoryPath, isDirectory: true))
        XCTAssertTrue(profileManager.streamCache.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let removals = await engine.removals
        XCTAssertEqual(removals.last?.deleteFiles, false)
        let secondExtract = try await cache.extractCachedDirectoryForDownload(infoHash: hash)
        XCTAssertNil(secondExtract)

        // clearAllCache removes entries, engine torrents and files.
        let hash2 = hexHash("9")
        let prepared2 = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-9", infoHash: hash2),
            titleID: "tmdb:7",
            episodeID: nil,
            infoHashOverride: nil
        )
        await cache.clearAllCache()
        XCTAssertTrue(profileManager.streamCache.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared2.cacheDirectoryPath))
        XCTAssertEqual(cache.totalCacheBytes(), 0)
        let listAfterClear = try await engine.list()
        XCTAssertTrue(listAfterClear.isEmpty)
    }

    func testPrepareStreamSelectsOnlyActiveFileOnMultiFileTorrent() async throws {
        let cacheDirectory = try makeDirectory("cache-multi-file")
        let base = FakeTorrentEngine()
        await base.configure(files: [
            TorrentFile(index: 0, name: "Show.S01E01.1080p.mkv", length: 2_000_000_000),
            TorrentFile(index: 1, name: "Show.S01E02.1080p.mkv", length: 2_000_000_000),
            TorrentFile(index: 2, name: "Show.S01E03.1080p.mkv", length: 500_000_000),
            TorrentFile(index: 3, name: "readme.nfo", length: 2_000)
        ])
        let engine = SelectionRecordingTorrentEngine(base: base)
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)

        let stream = TorrentTestSupport.torrentStream(
            id: "stream-multi-explicit",
            infoHash: hexHash("7"),
            fileIndex: 1,
            fileName: "Show.S01E02.1080p.mkv"
        )
        let prepared = try await cache.prepareStream(
            stream: stream,
            titleID: "tmdb:1396",
            episodeID: "tmdb:1396:1:2",
            infoHashOverride: nil
        )
        XCTAssertEqual(prepared.fileIndex, 1)
        XCTAssertEqual(prepared.fileName, "Show.S01E02.1080p.mkv")

        var calls = await engine.selectionCalls
        XCTAssertEqual(calls, [
            SelectionRecordingTorrentEngine.SelectionCall(torrentID: prepared.torrentID, fileIndex: 1)
        ])

        // With no explicit file preference, the largest non-sample video wins
        // (lower index breaks the tie) and that index is selected.
        let fallbackStream = TorrentTestSupport.torrentStream(
            id: "stream-multi-fallback",
            infoHash: hexHash("6")
        )
        let fallbackPrepared = try await cache.prepareStream(
            stream: fallbackStream,
            titleID: "tmdb:1396",
            episodeID: "tmdb:1396:1:1",
            infoHashOverride: nil
        )
        XCTAssertEqual(fallbackPrepared.fileIndex, 0)
        calls = await engine.selectionCalls
        XCTAssertEqual(calls, [
            SelectionRecordingTorrentEngine.SelectionCall(torrentID: prepared.torrentID, fileIndex: 1),
            SelectionRecordingTorrentEngine.SelectionCall(
                torrentID: fallbackPrepared.torrentID,
                fileIndex: 0
            )
        ])
    }

    func testPrepareStreamDoesNotSelectOnlyFileOnSingleFileTorrent() async throws {
        let cacheDirectory = try makeDirectory("cache-single-file")
        let base = FakeTorrentEngine()
        await base.configure(files: [
            TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 500_000_000)
        ])
        let engine = SelectionRecordingTorrentEngine(base: base)
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)

        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-single", infoHash: hexHash("8")),
            titleID: "tmdb:550",
            episodeID: nil,
            infoHashOverride: nil
        )
        XCTAssertEqual(prepared.fileIndex, 0)
        let calls = await engine.selectionCalls
        XCTAssertTrue(
            calls.isEmpty,
            "Single-file torrents must not request a file-selection update"
        )
    }

    func testPrepareStreamToleratesFileSelectionFailure() async throws {
        let cacheDirectory = try makeDirectory("cache-selection-failure")
        let base = FakeTorrentEngine()
        await base.configure(files: [
            TorrentFile(index: 0, name: "Show.S01E01.mkv", length: 900_000_000),
            TorrentFile(index: 1, name: "Show.S01E02.mkv", length: 800_000_000)
        ])
        let engine = SelectionRecordingTorrentEngine(base: base)
        await engine.setShouldFailSelection(true)
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)

        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-failure", infoHash: hexHash("5")),
            titleID: "tmdb:1",
            episodeID: nil,
            infoHashOverride: nil
        )
        XCTAssertEqual(prepared.fileIndex, 0)
        let calls = await engine.selectionCalls
        XCTAssertEqual(calls.count, 1, "Selection failure must not abort playback preparation")
    }

    func testFailedFileSelectionIsRetriedUntilItWorks() async throws {
        let base = FakeTorrentEngine()
        await base.configure(files: [
            TorrentFile(index: 0, name: "Show.S01E01.mkv", length: 900_000_000),
            TorrentFile(index: 1, name: "Show.S01E02.mkv", length: 800_000_000)
        ])
        let engine = SelectionRecordingTorrentEngine(base: base)
        await engine.setShouldFailSelection(true)
        let (_, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: try makeDirectory("cache-selection-retry"),
            selectionRetryDelay: .milliseconds(10)
        )
        let hash = hexHash("5")
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "pack", infoHash: hash),
            titleID: "tmdb:1", episodeID: nil, infoHashOverride: nil
        )

        try await waitForSelections(of: engine, toReach: 3)
        await engine.setShouldFailSelection(false)
        let failed = await engine.selectionCalls.count
        try await waitForSelections(of: engine, toReach: failed + 1)
        try await Task.sleep(for: .milliseconds(100))
        let calls = await engine.selectionCalls
        XCTAssertEqual(calls.count, failed + 1, "A successful selection ends the retries")
        XCTAssertEqual(calls.last, .init(torrentID: prepared.torrentID, fileIndex: 0))
    }

    func testFileSelectionRetriesEndWithTheSession() async throws {
        let base = FakeTorrentEngine()
        await base.configure(files: [
            TorrentFile(index: 0, name: "Show.S01E01.mkv", length: 900_000_000),
            TorrentFile(index: 1, name: "Show.S01E02.mkv", length: 800_000_000)
        ])
        let engine = SelectionRecordingTorrentEngine(base: base)
        await engine.setShouldFailSelection(true)
        let (_, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: try makeDirectory("cache-selection-stop"),
            selectionRetryDelay: .milliseconds(10)
        )
        let hash = hexHash("5")
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "pack", infoHash: hash),
            titleID: "tmdb:1", episodeID: nil, infoHashOverride: nil
        )
        try await waitForSelections(of: engine, toReach: 2)
        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hash)
        let atStop = await engine.selectionCalls.count
        try await Task.sleep(for: .milliseconds(100))
        let afterStop = await engine.selectionCalls.count
        XCTAssertEqual(afterStop, atStop)
    }

    private func waitForSelections(
        of engine: SelectionRecordingTorrentEngine,
        toReach count: Int
    ) async throws {
        for _ in 0..<200 {
            if await engine.selectionCalls.count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected \(count) selection calls")
    }

    func testStopStreamingSessionPausesAndReopenResumesWithoutReAdding() async throws {
        let cacheDirectory = try makeDirectory("cache-pause-reuse")
        let engine = FakeTorrentEngine()
        await engine.setSuspendPausesTorrent(true)
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 100_000_000)
        ])
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)
        let hash = hexHash("1")
        let stream = TorrentTestSupport.torrentStream(id: "stream-1", infoHash: hash)
        let first = try await cache.prepareStream(
            stream: stream,
            titleID: "tmdb:10",
            episodeID: nil,
            infoHashOverride: nil
        )
        let marker = URL(fileURLWithPath: first.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("video.mkv")
        try Data("cached".utf8).write(to: marker)

        await cache.stopStreamingSession(torrentID: first.torrentID, infoHash: hash)
        let managed = try await engine.list()
        XCTAssertEqual(managed.count, 1, "Closed stream stays in the session paused")
        XCTAssertTrue(managed[0].paused)
        XCTAssertEqual(managed[0].livePeers, 0)
        let removalsAfterStop = await engine.removals
        XCTAssertTrue(removalsAfterStop.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        let second = try await cache.prepareStream(
            stream: stream,
            titleID: "tmdb:10",
            episodeID: nil,
            infoHashOverride: nil
        )
        XCTAssertEqual(second.torrentID, first.torrentID)
        XCTAssertEqual(second.streamURL, first.streamURL)
        let added = await engine.addedTorrents
        XCTAssertEqual(added.count, 1, "Reopen must reuse the paused torrent")
        let resumed = await engine.resumedTorrentIDs
        XCTAssertEqual(resumed, [first.torrentID])
        XCTAssertEqual(try Data(contentsOf: marker), Data("cached".utf8))
    }

    func testEvictionAndClearCacheStopPausedClosedStreams() async throws {
        let cacheDirectory = try makeDirectory("cache-paused-lru")
        let engine = FakeTorrentEngine()
        await engine.setSuspendPausesTorrent(true)
        let file = TorrentFile(index: 0, name: "video.mkv", length: 400_000_000)
        await engine.configure(files: [file])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory,
            measureDirectory: {
                FileManager.default.fileExists(atPath: $0.path) ? 400_000_000 : 0
            }
        )
        try await profileManager.updateSettings(AppSettings(streamCacheLimitGB: 1))

        let hashA = hexHash("a")
        let hashB = hexHash("b")
        let hashC = hexHash("c")
        let preparedA = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-a", infoHash: hashA),
            titleID: "tmdb:1",
            episodeID: nil,
            infoHashOverride: nil
        )
        await cache.stopStreamingSession(torrentID: preparedA.torrentID, infoHash: hashA)
        let preparedB = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-b", infoHash: hashB),
            titleID: "tmdb:2",
            episodeID: nil,
            infoHashOverride: nil
        )
        await cache.stopStreamingSession(torrentID: preparedB.torrentID, infoHash: hashB)
        var entryA = try XCTUnwrap(profileManager.streamCache.first(where: { $0.infoHash == hashA }))
        entryA.lastAccessedAt = Date(timeIntervalSince1970: 1_000)
        try await profileManager.upsertStreamCacheEntry(entryA)
        var entryB = try XCTUnwrap(profileManager.streamCache.first(where: { $0.infoHash == hashB }))
        entryB.lastAccessedAt = Date(timeIntervalSince1970: 2_000)
        try await profileManager.upsertStreamCacheEntry(entryB)

        // A and B are paused in the session; preparing C evicts A.
        let preparedC = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-c", infoHash: hexHash("c")),
            titleID: "tmdb:3",
            episodeID: nil,
            infoHashOverride: nil
        )
        XCTAssertEqual(Set(profileManager.streamCache.map(\.infoHash)), [hashB, hashC])
        XCTAssertFalse(FileManager.default.fileExists(atPath: preparedA.cacheDirectoryPath))
        let removalsAfterEvict = await engine.removals
        XCTAssertTrue(
            removalsAfterEvict.contains {
                $0.torrentID == preparedA.torrentID && $0.deleteFiles == false
            },
            "Eviction must remove the paused torrent from the session"
        )

        // Clear Cache also drops paused closed streams and active ones.
        await cache.stopStreamingSession(torrentID: preparedC.torrentID, infoHash: hexHash("c"))
        await cache.clearAllCache()
        XCTAssertTrue(profileManager.streamCache.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: preparedB.cacheDirectoryPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: preparedC.cacheDirectoryPath))
        let listed = try await engine.list()
        XCTAssertTrue(listed.isEmpty)
        XCTAssertEqual(cache.totalCacheBytes(), 0)
    }

    func testExtractCachedDirectoryRemovesPausedClosedStream() async throws {
        let cacheDirectory = try makeDirectory("cache-paused-extract")
        let engine = FakeTorrentEngine()
        await engine.setSuspendPausesTorrent(true)
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 10_000_000)
        ])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        let hash = hexHash("2")
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-2", infoHash: hash),
            titleID: "tmdb:20",
            episodeID: nil,
            infoHashOverride: nil
        )
        let marker = URL(fileURLWithPath: prepared.cacheDirectoryPath, isDirectory: true)
            .appendingPathComponent("video.mkv")
        try Data("buffered".utf8).write(to: marker)
        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hash)
        let afterStop = try await engine.list()
        XCTAssertEqual(afterStop.count, 1)

        let extracted = try await cache.extractCachedDirectoryForDownload(infoHash: hash)
        XCTAssertEqual(extracted?.standardizedFileURL.path, prepared.cacheDirectoryPath)
        XCTAssertTrue(profileManager.streamCache.isEmpty)
        let afterExtract = try await engine.list()
        XCTAssertTrue(afterExtract.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let removals = await engine.removals
        XCTAssertTrue(removals.contains { $0.torrentID == prepared.torrentID && $0.deleteFiles == false })
    }

    func testPrepareStreamMigratesStaleAbsoluteCacheDirectoryPath() async throws {
        let oldCacheRoot = try makeDirectory("cache-old-container")
        let newCacheRoot = try makeDirectory("cache-new-container")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 50_000_000)
        ])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: newCacheRoot
        )
        let hash = hexHash("3")
        let oldDirectory = oldCacheRoot.appendingPathComponent(hash, isDirectory: true)
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        try Data("old-container-bytes".utf8).write(to: oldDirectory.appendingPathComponent("video.mkv"))
        try await profileManager.upsertStreamCacheEntry(
            StreamCacheEntry(
                titleID: "tmdb:30",
                infoHash: hash,
                fileIndex: 0,
                fileName: "video.mkv",
                sizeBytes: 50_000_000,
                directoryPath: oldDirectory.path,
                lastAccessedAt: Date(timeIntervalSince1970: 1_000)
            )
        )

        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-3", infoHash: hash),
            titleID: "tmdb:30",
            episodeID: nil,
            infoHashOverride: nil
        )
        let expectedDirectory = newCacheRoot.appendingPathComponent(hash, isDirectory: true)
        XCTAssertEqual(prepared.cacheDirectoryPath, expectedDirectory.path)
        XCTAssertEqual(
            try Data(contentsOf: expectedDirectory.appendingPathComponent("video.mkv")),
            Data("old-container-bytes".utf8)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldDirectory.path))
        let entry = try XCTUnwrap(profileManager.streamCache.first)
        XCTAssertEqual(entry.directoryPath, expectedDirectory.path)
        let added = await engine.addedTorrents
        XCTAssertEqual(added.first?.outputDirectory, expectedDirectory.path)
    }

    func testPrepareStreamAddsDefaultTrackersOnlyWhenMissing() async throws {
        let cacheDirectory = try makeDirectory("cache-trackers")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 50_000_000)
        ])
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)

        let bareHash = hexHash("4")
        _ = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "bare", infoHash: bareHash),
            titleID: "tmdb:40",
            episodeID: nil,
            infoHashOverride: nil
        )
        let addedBare = await engine.addedTorrents
        let bareMagnet = try XCTUnwrap(addedBare.first?.magnetURI)
        XCTAssertTrue(bareMagnet.hasPrefix("magnet:?xt=urn:btih:\(bareHash)&tr="), bareMagnet)
        for tracker in TorrentMagnet.defaultPublicTrackers {
            let encoded = tracker.addingPercentEncoding(
                withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            )!
            XCTAssertTrue(bareMagnet.contains("tr=\(encoded)"), "missing \(tracker) in \(bareMagnet)")
        }

        let privateHash = hexHash("5")
        let privateMagnet = "magnet:?xt=urn:btih:\(privateHash)&tr=https%3A%2F%2Fprivate.example%2Fannounce"
        _ = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(
                id: "private",
                infoHash: privateHash,
                magnetURI: privateMagnet
            ),
            titleID: "tmdb:41",
            episodeID: nil,
            infoHashOverride: nil
        )
        let addedPrivate = await engine.addedTorrents
        XCTAssertEqual(addedPrivate.last?.magnetURI, privateMagnet)
    }

    func testPrepareStreamReconcilesTorrentFromDifferentFolder() async throws {
        let cacheDirectory = try makeDirectory("cache-reconcile")
        let oldFolder = try makeDirectory("old-folder")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [
            TorrentFile(index: 0, name: "video.mkv", length: 50_000_000)
        ])
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)
        let hash = hexHash("c")
        let oldFile = oldFolder.appendingPathComponent("video.mkv")
        try Data("old-folder-bytes".utf8).write(to: oldFile)
        let existing = try await engine.addMagnet(
            "magnet:?xt=urn:btih:\(hash)",
            outputDirectory: oldFolder.path,
            paused: true
        )

        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-reconcile", infoHash: hash),
            titleID: "tmdb:50",
            episodeID: nil,
            infoHashOverride: nil
        )
        let expectedDirectory = cacheDirectory.appendingPathComponent(hash, isDirectory: true)
        XCTAssertEqual(prepared.cacheDirectoryPath, expectedDirectory.path)
        let managed = try await engine.list()
        XCTAssertEqual(managed.count, 1)
        XCTAssertEqual(managed[0].outputFolder, expectedDirectory.path)
        let added = await engine.addedTorrents
        XCTAssertEqual(added.last?.outputDirectory, expectedDirectory.path)
        let removals = await engine.removals
        XCTAssertTrue(
            removals.contains { $0.torrentID == existing.id && $0.deleteFiles == false },
            "old-folder torrent must be removed without deleting its files"
        )
        XCTAssertEqual(try Data(contentsOf: oldFile), Data("old-folder-bytes".utf8))
    }

    func testClearAndExtractIgnoreSameHashTorrentOutsideCacheRoot() async throws {
        let cacheDirectory = try makeDirectory("cache-scope")
        let downloadsDirectory = try makeDirectory("downloads-scope")
        let engine = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "video.mkv", length: 1_000)
        await engine.configure(files: [file])
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        let hash = hexHash("d")
        let cacheSubdir = cacheDirectory.appendingPathComponent(hash, isDirectory: true)
        try FileManager.default.createDirectory(at: cacheSubdir, withIntermediateDirectories: true)
        let cachedFile = cacheSubdir.appendingPathComponent("video.mkv")
        try Data("cache-bytes".utf8).write(to: cachedFile)
        try await profileManager.upsertStreamCacheEntry(
            StreamCacheEntry(
                titleID: "tmdb:51",
                infoHash: hash,
                fileIndex: 0,
                fileName: "video.mkv",
                sizeBytes: 1_000,
                directoryPath: cacheSubdir.path
            )
        )
        let downloadTorrent = await engine.simulateRestoredTorrent(
            infoHash: hash,
            outputDirectory: downloadsDirectory.path,
            files: [file]
        )

        let extracted = try await cache.extractCachedDirectoryForDownload(infoHash: hash)
        XCTAssertEqual(extracted?.standardizedFileURL.path, cacheSubdir.standardizedFileURL.path)
        let afterExtract = try await engine.list()
        XCTAssertTrue(
            afterExtract.contains { $0.id == downloadTorrent.id },
            "extraction must not remove a Download-folder torrent with the same hash"
        )
        let removalsAfterExtract = await engine.removals
        XCTAssertFalse(removalsAfterExtract.contains { $0.torrentID == downloadTorrent.id })

        try FileManager.default.createDirectory(at: cacheSubdir, withIntermediateDirectories: true)
        try Data("cache-bytes".utf8).write(to: cachedFile)
        try await profileManager.upsertStreamCacheEntry(
            StreamCacheEntry(
                titleID: "tmdb:51",
                infoHash: hash,
                fileIndex: 0,
                fileName: "video.mkv",
                sizeBytes: 1_000,
                directoryPath: cacheSubdir.path
            )
        )
        await cache.clearAllCache()
        XCTAssertTrue(profileManager.streamCache.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cachedFile.path))
        let afterClear = try await engine.list()
        XCTAssertTrue(
            afterClear.contains { $0.id == downloadTorrent.id },
            "Clear Cache must not remove a torrent outside the Stream Cache root"
        )
        let removalsAfterClear = await engine.removals
        XCTAssertFalse(removalsAfterClear.contains { $0.torrentID == downloadTorrent.id })
    }

    func testPrepareStreamAfterEngineRestartUsesRestoredTorrentIDAndRebuildsMaps() async throws {
        let cacheDirectory = try makeDirectory("cache-restart")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [TorrentFile(index: 0, name: "Movie.mkv", length: 1_000)])
        await engine.setSuspendPausesTorrent(true)
        let (_, cache) = try await makeManager(engine: engine, cacheDirectory: cacheDirectory)
        let hash = hexHash("e")
        let stream = TorrentTestSupport.torrentStream(id: "stream-restart", infoHash: hash)

        let first = try await cache.prepareStream(stream: stream, titleID: "tmdb:60")
        XCTAssertEqual(first.torrentID, 1)

        await engine.simulateRestartPreservingTorrents()
        let restored = try await engine.list()
        let restoredID = try XCTUnwrap(restored.first?.id)
        XCTAssertNotEqual(restoredID, first.torrentID)
        XCTAssertTrue(try XCTUnwrap(restored.first).paused)
        await engine.enqueueHealthResults([.restarted])

        let second = try await cache.prepareStream(stream: stream, titleID: "tmdb:60")

        XCTAssertEqual(second.torrentID, restoredID)
        let added = await engine.addedTorrents
        XCTAssertEqual(added.count, 1, "the restored torrent must be reused, not re-added")
        let resumed = await engine.resumedTorrentIDs
        XCTAssertEqual(resumed, [restoredID])

        // The active map must point at the restored ID so closing pauses it.
        await cache.stopStreamingSession(torrentID: restoredID, infoHash: hash)
        let paused = await engine.pausedTorrentIDs
        XCTAssertEqual(paused, [restoredID])
        let afterCloseStatus = await engine.currentStatus(id: restoredID)
        let afterClose = try XCTUnwrap(afterCloseStatus)
        XCTAssertTrue(afterClose.paused)
    }

    func testStoppingWithStaleIDLeavesTheTorrentNowUsingThatIDAlone() async throws {
        let engine = FakeTorrentEngine()
        await engine.setSuspendPausesTorrent(true)
        let (_, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: try makeDirectory("cache-stale-id")
        )
        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "s", infoHash: hexHash("a")),
            titleID: "tmdb:1"
        )

        // After a restart the Stream has a new ID and a running Download holds
        // the old one.
        var streamStatus = try requireValue(await engine.currentStatus(id: prepared.torrentID))
        var downloadStatus = streamStatus
        downloadStatus.infoHash = hexHash("b")
        downloadStatus.outputFolder = "/downloads/b"
        streamStatus.id = 99
        await engine.setStatus(downloadStatus)
        await engine.setStatus(streamStatus)

        await cache.stopStreamingSession(torrentID: prepared.torrentID, infoHash: hexHash("a"))

        let download = await engine.currentStatus(id: prepared.torrentID)
        let stream = await engine.currentStatus(id: 99)
        XCTAssertEqual(download?.paused, false)
        XCTAssertEqual(stream?.paused, true)
        let removals = await engine.removals
        XCTAssertTrue(removals.isEmpty)
    }

    func testRecoverAfterEngineRestartRebuildsBorrowedDownloadTorrentIDs() async throws {
        let cacheDirectory = try makeDirectory("cache-borrowed-restart")
        let downloadsDirectory = try makeDirectory("downloads-borrowed-restart")
        let engine = FakeTorrentEngine()
        await engine.configure(files: [TorrentFile(index: 0, name: "Movie.mkv", length: 1_000)])
        await engine.setSuspendPausesTorrent(true)
        let (profileManager, cache) = try await makeManager(
            engine: engine,
            cacheDirectory: cacheDirectory
        )
        let hash = hexHash("b")
        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let restored = await engine.simulateRestoredTorrent(
            infoHash: hash,
            outputDirectory: downloadsDirectory.path
        )
        try await profileManager.upsertDownload(
            DownloadItem(
                id: "tmdb:61:Movie",
                titleID: "tmdb:61",
                displayName: "Movie",
                infoHash: hash,
                magnetURI: "magnet:?xt=urn:btih:\(hash)",
                outputPath: downloadsDirectory.appendingPathComponent("Movie.mkv").path,
                totalBytes: 1_000,
                downloadedBytes: 10,
                state: .paused
            )
        )

        let prepared = try await cache.prepareStream(
            stream: TorrentTestSupport.torrentStream(id: "stream-borrowed", infoHash: hash),
            titleID: "tmdb:61"
        )
        XCTAssertEqual(prepared.torrentID, restored.id)
        XCTAssertTrue(cache.isPlayingDownload(torrentID: restored.id))

        await engine.simulateRestartPreservingTorrents()
        let reissued = try requireValue(await engine.list().first)
        XCTAssertNotEqual(reissued.id, restored.id)

        await cache.recoverAfterEngineRestart()
        XCTAssertFalse(cache.isPlayingDownload(torrentID: restored.id))
        XCTAssertTrue(cache.isPlayingDownload(torrentID: reissued.id))

        await cache.stopStreamingSession(torrentID: reissued.id, infoHash: hash)
        let paused = await engine.pausedTorrentIDs
        XCTAssertEqual(
            paused,
            [reissued.id],
            "closing a borrowed playback must pause the rebuilt torrent ID"
        )
    }
}

/// Wraps `FakeTorrentEngine` to record `selectOnlyFile` calls without
/// modifying the shared test double used by other suites.
private actor SelectionRecordingTorrentEngine: TorrentEngineProtocol {
    struct SelectionCall: Sendable, Equatable {
        var torrentID: Int
        var fileIndex: Int
    }

    private let base: FakeTorrentEngine
    private(set) var selectionCalls: [SelectionCall] = []
    private var shouldFailSelection = false

    init(base: FakeTorrentEngine) {
        self.base = base
    }

    func setShouldFailSelection(_ value: Bool) {
        shouldFailSelection = value
    }

    func start() async throws -> UInt16 {
        try await base.start()
    }

    func httpPort() async throws -> UInt16 {
        try await base.httpPort()
    }

    func addMagnet(
        _ magnetURI: String,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus {
        try await base.addMagnet(magnetURI, outputDirectory: outputDirectory, paused: paused)
    }

    func addTorrentBytes(
        _ data: Data,
        outputDirectory: String?,
        paused: Bool
    ) async throws -> TorrentStatus {
        try await base.addTorrentBytes(data, outputDirectory: outputDirectory, paused: paused)
    }

    func streamURL(torrentID: Int, fileIndex: Int) async throws -> URL {
        try await base.streamURL(torrentID: torrentID, fileIndex: fileIndex)
    }

    func selectOnlyFile(torrentID: Int, fileIndex: Int) async throws {
        selectionCalls.append(SelectionCall(torrentID: torrentID, fileIndex: fileIndex))
        if shouldFailSelection {
            throw TorrentEngineError.operationFailed("selectOnlyFile: simulated failure")
        }
    }

    func status(torrentID: Int) async throws -> TorrentStatus {
        try await base.status(torrentID: torrentID)
    }

    func list() async throws -> [TorrentStatus] {
        try await base.list()
    }

    func pause(torrentID: Int) async throws {
        try await base.pause(torrentID: torrentID)
    }

    func resume(torrentID: Int) async throws {
        try await base.resume(torrentID: torrentID)
    }

    func remove(torrentID: Int, deleteFiles: Bool) async throws {
        try await base.remove(torrentID: torrentID, deleteFiles: deleteFiles)
    }

    func stop() async {
        await base.stop()
    }
}
