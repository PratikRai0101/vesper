import XCTest
@testable import Vesper

actor CachedRangesTorrentEngine: TorrentEngineProtocol {
    struct CachedRangeCall: Sendable, Equatable {
        let torrentID: Int
        let fileIndex: Int
    }

    private let base: FakeTorrentEngine
    private var ranges: [ClosedRange<Double>] = []
    private(set) var cachedRangeCalls: [CachedRangeCall] = []

    init(base: FakeTorrentEngine) {
        self.base = base
    }

    func setRanges(_ ranges: [ClosedRange<Double>]) {
        self.ranges = ranges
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
        try await base.selectOnlyFile(torrentID: torrentID, fileIndex: fileIndex)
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

    func cachedRanges(torrentID: Int, fileIndex: Int) async throws -> [ClosedRange<Double>] {
        cachedRangeCalls.append(CachedRangeCall(torrentID: torrentID, fileIndex: fileIndex))
        return ranges
    }

    func stop() async {
        await base.stop()
    }
}

@MainActor
final class PlayerSeekCacheTests: XCTestCase {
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

    // MARK: - Helpers

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = try TorrentTestSupport.makeTemporaryDirectory(label)
        temporaryDirectories.append(directory)
        return directory
    }

    private func makeProfileManager() async throws -> ProfileManager {
        let directory = try makeDirectory("store-\(UUID().uuidString)")
        return try await TorrentTestSupport.makeProfileManager(baseDirectory: directory)
    }

    private func makeCache(
        engine: TorrentEngineProtocol,
        profileManager: ProfileManager
    ) async throws -> StreamCacheManager {
        let directory = try makeDirectory("cache-\(UUID().uuidString)")
        return StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: directory
        )
    }

    private func makeKeepAlive() -> BackgroundDownloadKeepAlive {
        BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
    }

    private func directStream(
        id: String = "direct-1",
        url: String = "https://cdn.example.com/movie.mp4"
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: "1080p Direct",
            source: .direct(url: URL(string: url)!),
            quality: "1080p"
        )
    }

    private func ranked(_ stream: Vesper.Stream) -> RankedStream {
        RankedStream(
            stream: stream,
            guardDecision: .allowed,
            isLocalDownload: false,
            score: 1_000
        )
    }

    private func makeTitle(runtimeMinutes: Int = 120) -> Title {
        Title(
            tmdbID: 550,
            name: "Test Title",
            kind: .movie,
            runtimeMinutes: runtimeMinutes
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 1.0,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    private func makePlaybackController(
        profileManager: ProfileManager,
        cache: StreamCacheManager,
        keepAlive: BackgroundDownloadKeepAlive,
        mock: MockPlayerEngine,
        runtimeMinutes: Int = 120,
        seekCoalesceInterval: TimeInterval = 0,
        seekWatchdogDelay: TimeInterval = 5.0
    ) -> PlayerController {
        let controller = PlayerController(
            title: makeTitle(runtimeMinutes: runtimeMinutes),
            initialStream: ranked(directStream()),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            torrentPollInterval: 0.01,
            seekCoalesceInterval: seekCoalesceInterval,
            seekWatchdogDelay: seekWatchdogDelay
        )
        controller.attachEngine(mock)
        return controller
    }

    private func makeTorrentController(
        base: FakeTorrentEngine,
        engine: CachedRangesTorrentEngine,
        mock: MockPlayerEngine,
        seekWatchdogDelay: TimeInterval = 5.0,
        fileIndex: Int? = nil
    ) async throws -> PlayerController {
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: engine, profileManager: profileManager)
        let hash = String(repeating: "a", count: 40)
        let stream = TorrentTestSupport.torrentStream(
            id: "torrent-1",
            infoHash: hash,
            fileIndex: fileIndex
        )
        let controller = PlayerController(
            title: makeTitle(runtimeMinutes: 120),
            initialStream: ranked(stream),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: makeKeepAlive(),
            torrentEngine: engine,
            torrentPollInterval: 0.01,
            seekWatchdogDelay: seekWatchdogDelay
        )
        controller.attachEngine(mock)
        return controller
    }

    // MARK: - Seek in-flight state

    func testStaleEngineTicksAndSupersededCompletionsAreIgnoredDuringSeek() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: makeKeepAlive(),
            mock: mock
        )
        await controller.start()
        controller.updatePlaybackTime(600, duration: 7200)
        controller.play()

        controller.seek(to: 3600)
        XCTAssertEqual(controller.currentTime, 3600, accuracy: 0.0001)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 3600, accuracy: 0.0001)

        // A tick from the old playback position must not move the playhead.
        controller.updatePlaybackTime(612, duration: 7200)
        XCTAssertEqual(controller.currentTime, 3600, accuracy: 0.0001)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 3600, accuracy: 0.0001)

        // A newer seek supersedes the first; the old completion is ignored.
        controller.seek(to: 4200)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 4200, accuracy: 0.0001)
        let oldCompletion = try XCTUnwrap(mock.seekCompletions.first)
        oldCompletion(true)
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 4200, accuracy: 0.0001)
        XCTAssertEqual(controller.currentTime, 4200, accuracy: 0.0001)

        // The newest completion clears the pending target; later ticks land.
        mock.completeLastSeek(true)
        let cleared = await waitUntil { controller.pendingSeekTarget == nil }
        XCTAssertTrue(cleared)
        controller.updatePlaybackTime(4197, duration: 7200)
        XCTAssertEqual(controller.currentTime, 4197, accuracy: 0.0001)

        await controller.close()
    }

    func testPausedSeekCompletionClearsPendingAndStaysPaused() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: makeKeepAlive(),
            mock: mock
        )
        await controller.start()
        controller.updatePlaybackTime(30, duration: 7200)
        controller.play()
        await controller.pause()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(mock.isPlaying)

        controller.seek(to: 1800)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 1800, accuracy: 0.0001)
        mock.completeLastSeek(true)
        let cleared = await waitUntil { controller.pendingSeekTarget == nil }
        XCTAssertTrue(cleared)
        XCTAssertEqual(controller.currentTime, 1800, accuracy: 0.0001)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(mock.isPlaying)

        await controller.close()
    }

    // MARK: - Seek failure, watchdog and recovery

    func testFailedSeekReloadsOnceAtTargetAndReselectsChosenTracks() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: makeKeepAlive(),
            mock: mock
        )
        await controller.start()
        controller.updatePlaybackTime(100, duration: 7200)

        let audioA = PlayerTrack(id: "embedded:audio:1", name: "English", language: "en")
        let audioB = PlayerTrack(id: "embedded:audio:2", name: "Hindi", language: "hi")
        let subtitleA = PlayerTrack(id: "embedded:subtitle:1", name: "English", language: "en")
        let subtitleB = PlayerTrack(id: "embedded:subtitle:2", name: "Spanish", language: "es")
        controller.updateEngineTracks(audio: [audioA, audioB], subtitle: [subtitleA, subtitleB])
        controller.selectAudioTrack(audioB)
        await controller.selectSubtitleTrack(subtitleB)
        let audioSelects = mock.selectedAudioTrackIDs.count
        let subtitleSelects = mock.selectedSubtitleTracks.count

        controller.seek(to: 1500)
        mock.completeLastSeek(false)
        let reloaded = await waitUntil { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(mock.loadedStartTime, 1500, accuracy: 0.0001)
        XCTAssertNil(controller.pendingSeekTarget)
        XCTAssertTrue(controller.isBuffering)

        // Engine reloads and enumerates its tracks again; chosen tracks return.
        controller.updateEngineTracks(audio: [audioA, audioB], subtitle: [subtitleA, subtitleB])
        XCTAssertEqual(mock.selectedAudioTrackIDs.count, audioSelects + 1)
        XCTAssertEqual(mock.selectedAudioTrackIDs.last, audioB.id)
        XCTAssertEqual(mock.selectedSubtitleTracks.count, subtitleSelects + 1)
        XCTAssertEqual(mock.selectedSubtitleTracks.compactMap { $0 }.last?.id, subtitleB.id)

        // A failed seek only reloads once; it does not loop.
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(mock.loadCount, 2)

        await controller.close()
    }

    func testSeekWatchdogReloadsOnceAndLateCompletionIsIgnored() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: makeKeepAlive(),
            mock: mock,
            seekWatchdogDelay: 0.05
        )
        await controller.start()
        controller.updatePlaybackTime(10, duration: 7200)
        controller.play()

        controller.seek(to: 2400)
        XCTAssertEqual(mock.loadCount, 1)
        let reloaded = await waitUntil(timeout: 0.5) { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(mock.loadedStartTime, 2400, accuracy: 0.0001)
        XCTAssertNil(controller.pendingSeekTarget)

        // The late completion from the pre-watchdog seek must not disturb it.
        mock.completeLastSeek(true)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(controller.currentTime, 2400, accuracy: 0.0001)
        XCTAssertEqual(mock.loadCount, 2)

        // No repeated reload loop after the single recovery attempt.
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(mock.loadCount, 2)

        await controller.close()
    }

    func testSeekWatchdogDefersWhileTorrentMakesProgressThenReloadsOnce() async throws {
        let base = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 1_000_000_000)
        await base.configure(files: [file], totalBytes: 1_000_000_000)
        let engine = CachedRangesTorrentEngine(base: base)
        let mock = MockPlayerEngine()
        let controller = try await makeTorrentController(
            base: base,
            engine: engine,
            mock: mock,
            seekWatchdogDelay: 0.1
        )
        await controller.start()
        let torrentID = try XCTUnwrap(controller.activeTorrentID)
        let hash = String(repeating: "a", count: 40)
        let folder = await base.currentStatus(id: torrentID)?.outputFolder ?? ""
        controller.updatePlaybackTime(10, duration: 7200)
        controller.play()

        func status(progressBytes: Int64, speed: Int64 = 1_000_000) -> TorrentStatus {
            TorrentStatus(
                id: torrentID,
                infoHash: hash,
                name: "Movie",
                state: "live",
                paused: false,
                finished: false,
                progressBytes: progressBytes,
                totalBytes: 1_000_000_000,
                downloadSpeedBps: speed,
                livePeers: 4,
                seenPeers: 6,
                outputFolder: folder,
                files: [file]
            )
        }

        await base.setStatus(status(progressBytes: 0))
        controller.seek(to: 1800)
        XCTAssertEqual(mock.loadCount, 1)

        // Pieces keep arriving across more than one watchdog interval.
        for step in 1...4 {
            await base.setStatus(status(progressBytes: Int64(step) * 10_000_000))
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(mock.loadCount, 1, "A progressing torrent must not be reloaded")

        // Data still arriving for a piece that isn't complete yet counts too.
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(mock.loadCount, 1, "A downloading torrent must not be reloaded")

        await base.setStatus(status(progressBytes: 40_000_000, speed: 0))
        // Once progress stops, one reload lands the target; no loop follows.
        let reloaded = await waitUntil(timeout: 4) { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(mock.loadedStartTime, 1800, accuracy: 0.0001)
        XCTAssertNil(controller.pendingSeekTarget)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(mock.loadCount, 2)

        await controller.close()
    }

    func testSeekWatchdogDoesNotLoopWhenTorrentKeepsProgressing() async throws {
        let base = FakeTorrentEngine()
        let file = TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 1_000_000_000)
        await base.configure(files: [file], totalBytes: 1_000_000_000)
        let engine = CachedRangesTorrentEngine(base: base)
        let mock = MockPlayerEngine()
        let controller = try await makeTorrentController(
            base: base,
            engine: engine,
            mock: mock,
            seekWatchdogDelay: 0.05
        )
        await controller.start()
        let torrentID = try XCTUnwrap(controller.activeTorrentID)
        let hash = String(repeating: "a", count: 40)
        controller.updatePlaybackTime(10, duration: 7200)
        controller.play()

        await base.setStatus(
            TorrentStatus(
                id: torrentID,
                infoHash: hash,
                name: "Movie",
                state: "live",
                paused: false,
                finished: false,
                progressBytes: 0,
                totalBytes: 1_000_000_000,
                downloadSpeedBps: 500_000,
                files: [file]
            )
        )
        controller.seek(to: 900)
        for step in 1...15 {
            await base.setStatus(
                TorrentStatus(
                    id: torrentID,
                    infoHash: hash,
                    name: "Movie",
                    state: "live",
                    paused: false,
                    finished: false,
                    progressBytes: Int64(step) * 5_000_000,
                    totalBytes: 1_000_000_000,
                    downloadSpeedBps: 500_000,
                    files: [file]
                )
            )
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(mock.loadCount, 1)
        // Bounded timeout clears the pending seek instead of leaving the HUD stuck.
        XCTAssertNil(controller.pendingSeekTarget)
        XCTAssertEqual(controller.currentTime, 900, accuracy: 0.0001)

        await controller.close()
    }

    // MARK: - Cached bar ranges

    func testCachedBarRangesForDirectHTTPTrackCurrentAndBufferedEdge() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: makeKeepAlive(),
            mock: mock
        )
        await controller.start()
        controller.updatePlaybackTime(100, duration: 600)
        controller.updateBufferedTime(142)

        XCTAssertEqual(controller.cachedBarRanges.count, 1)
        XCTAssertEqual(controller.cachedBarRanges[0].lowerBound, 100.0 / 600.0, accuracy: 0.000_001)
        XCTAssertEqual(controller.cachedBarRanges[0].upperBound, 142.0 / 600.0, accuracy: 0.000_001)
        XCTAssertEqual(controller.cachedAheadSeconds, 42, accuracy: 0.0001)

        controller.updatePlaybackTime(120, duration: 600)
        XCTAssertEqual(controller.cachedBarRanges.count, 1)
        XCTAssertEqual(controller.cachedBarRanges[0].lowerBound, 120.0 / 600.0, accuracy: 0.000_001)
        XCTAssertEqual(controller.cachedBarRanges[0].upperBound, 142.0 / 600.0, accuracy: 0.000_001)
        XCTAssertEqual(controller.cachedAheadSeconds, 22, accuracy: 0.0001)

        controller.updateBufferedTime(120)
        XCTAssertTrue(controller.cachedBarRanges.isEmpty)
        XCTAssertEqual(controller.cachedAheadSeconds, 0, accuracy: 0.0001)

        await controller.close()
    }

    func testTorrentCachedRangesPollUseActiveFileIndexAndFurthestAhead() async throws {
        let base = FakeTorrentEngine()
        let file0 = TorrentFile(index: 0, name: "Movie.part1.mkv", length: 500_000_000)
        let file1 = TorrentFile(index: 1, name: "Movie.part2.mkv", length: 1_000_000_000)
        await base.configure(files: [file0, file1], totalBytes: 1_500_000_000)
        let engine = CachedRangesTorrentEngine(base: base)
        let mock = MockPlayerEngine()
        let controller = try await makeTorrentController(
            base: base,
            engine: engine,
            mock: mock,
            fileIndex: 1
        )
        await controller.start()
        controller.updatePlaybackTime(600, duration: 1_000)

        await engine.setRanges([0.0...0.2, 0.5...0.7])
        let polled = await waitUntil {
            controller.cachedBarRanges.count == 2
                && abs(controller.cachedBarRanges[1].lowerBound - 0.5) < 0.0001
                && abs(controller.cachedBarRanges[1].upperBound - 0.7) < 0.0001
        }
        XCTAssertTrue(polled)
        let calls = await engine.cachedRangeCalls
        XCTAssertFalse(calls.isEmpty)
        XCTAssertEqual(calls.last?.torrentID, controller.activeTorrentID)
        XCTAssertEqual(calls.last?.fileIndex, 1)

        // Disk band containing the playhead extends 100s ahead of 600s.
        XCTAssertEqual(controller.cachedAheadSeconds, 100, accuracy: 0.01)

        // RAM buffer shorter than the disk band does not shrink the indicator.
        controller.updateBufferedTime(640)
        XCTAssertEqual(controller.cachedAheadSeconds, 100, accuracy: 0.01)

        // RAM buffer beyond the disk band merges into one visible band.
        controller.updateBufferedTime(800)
        XCTAssertEqual(controller.cachedAheadSeconds, 200, accuracy: 0.01)
        XCTAssertEqual(controller.cachedBarRanges.count, 2)
        XCTAssertEqual(controller.cachedBarRanges[0].upperBound, 0.2, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedBarRanges[1].lowerBound, 0.5, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedBarRanges[1].upperBound, 0.8, accuracy: 0.0001)

        await controller.close()
        XCTAssertTrue(controller.cachedBarRanges.isEmpty)
        XCTAssertEqual(controller.cachedAheadSeconds, 0, accuracy: 0.0001)
    }

    func testCachedBarKeepsShowingWhatIsStillOnDiskAfterAJump() async throws {
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: FakeTorrentEngine(), profileManager: profileManager)
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: makeKeepAlive(),
            mock: MockPlayerEngine()
        )
        await controller.start()
        controller.updatePlaybackTime(100, duration: 1000)
        controller.updateStreamCachedTimes([50...200])
        XCTAssertEqual(controller.cachedBarRanges, [0.05...0.2])
        XCTAssertEqual(controller.cachedAheadSeconds, 100, accuracy: 0.001)

        controller.updatePlaybackTime(600, duration: 1000)
        controller.updateStreamCachedTimes([50...200, 600...650])
        controller.updateBufferedTime(660)
        XCTAssertEqual(controller.cachedBarRanges, [0.05...0.2, 0.6...0.66])
        await controller.close()
        XCTAssertTrue(controller.cachedBarRanges.isEmpty)
    }

    func testCachedBarRangesClearOnStreamSwitchAndClose() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let keepAlive = makeKeepAlive()
        let mock = MockPlayerEngine()
        let streamA = directStream(id: "direct-a", url: "https://cdn.example.com/a.mp4")
        let streamB = directStream(id: "direct-b", url: "https://cdn.example.com/b.mp4")
        let rankedA = ranked(streamA)
        let rankedB = ranked(streamB)
        let controller = PlayerController(
            title: makeTitle(),
            initialStream: rankedA,
            availableStreams: [rankedA, rankedB],
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive
        )
        controller.attachEngine(mock)
        await controller.start()
        controller.updatePlaybackTime(100, duration: 600)
        controller.updateBufferedTime(142)
        XCTAssertFalse(controller.cachedBarRanges.isEmpty)

        await controller.switchStream(to: rankedB)
        XCTAssertTrue(controller.cachedBarRanges.isEmpty)
        XCTAssertEqual(controller.cachedAheadSeconds, 0, accuracy: 0.0001)

        controller.updatePlaybackTime(100, duration: 600)
        controller.updateBufferedTime(160)
        XCTAssertFalse(controller.cachedBarRanges.isEmpty)

        await controller.close()
        XCTAssertTrue(controller.cachedBarRanges.isEmpty)
        XCTAssertEqual(controller.cachedAheadSeconds, 0, accuracy: 0.0001)
    }

    // MARK: - Buffer memory budget

    func testMemoryBudgetedBufferDurationCalculation() {
        let fourGB: UInt64 = 4 * 1024 * 1024 * 1024
        let hardCap = 400.0 * 1024 * 1024

        // Unknown size or duration keeps the 90s fallback.
        XCTAssertEqual(
            PlayerBufferBudget.maxBufferDuration(
                fileSize: 0,
                duration: 7200,
                availableMemoryBytes: fourGB
            ),
            90,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PlayerBufferBudget.maxBufferDuration(
                fileSize: 1_000_000,
                duration: 0,
                availableMemoryBytes: fourGB
            ),
            90,
            accuracy: 0.0001
        )

        // Available memory share is capped at 400 MB.
        XCTAssertEqual(
            PlayerBufferBudget.budgetBytes(availableMemoryBytes: 8 * 1024 * 1024 * 1024),
            hardCap,
            accuracy: 0.5
        )
        XCTAssertEqual(
            PlayerBufferBudget.budgetBytes(availableMemoryBytes: 800 * 1024 * 1024),
            200 * 1024 * 1024,
            accuracy: 0.5
        )

        // 80 Mbps remux: 400 MB budget / 10 MB/s = ~42s, not 900 MB.
        let highBitrateFile = 10_000_000.0 * 7200
        XCTAssertEqual(
            PlayerBufferBudget.maxBufferDuration(
                fileSize: highBitrateFile,
                duration: 7200,
                availableMemoryBytes: fourGB
            ),
            hardCap / 10_000_000.0,
            accuracy: 0.01
        )

        // Low-bitrate file is capped at 10 minutes.
        let lowBitrateFile = 250_000.0 * 7200
        XCTAssertEqual(
            PlayerBufferBudget.maxBufferDuration(
                fileSize: lowBitrateFile,
                duration: 7200,
                availableMemoryBytes: fourGB
            ),
            600,
            accuracy: 0.0001
        )

        // Scarce memory clamps to the 30s floor.
        XCTAssertEqual(
            PlayerBufferBudget.maxBufferDuration(
                fileSize: highBitrateFile,
                duration: 7200,
                availableMemoryBytes: 400 * 1024 * 1024
            ),
            30,
            accuracy: 0.0001
        )

        // Mid-range value uses the byte budget / average bitrate.
        XCTAssertEqual(
            PlayerBufferBudget.maxBufferDuration(
                fileSize: 1_000_000.0 * 1000,
                duration: 1000,
                availableMemoryBytes: 1_000_000_000
            ),
            250,
            accuracy: 0.01
        )

        // Every known result stays inside the sane range.
        for available in [UInt64(1), UInt64(400_000_000), UInt64(10_000_000_000)] {
            let value = PlayerBufferBudget.maxBufferDuration(
                fileSize: 3_600_000_000,
                duration: 3600,
                availableMemoryBytes: available
            )
            XCTAssertGreaterThanOrEqual(value, 30)
            XCTAssertLessThanOrEqual(value, 600)
        }
    }
}
