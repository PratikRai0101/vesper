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
        cacheDirectory: URL
    ) async throws -> (ProfileManager, StreamCacheManager) {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let cache = StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: cacheDirectory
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
            cacheDirectory: cacheDirectory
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
