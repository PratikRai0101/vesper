import Observation
import XCTest
@testable import Vesper

@MainActor
final class MockPlayerEngine: PlayerEngine {
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var isPlaying = false
    var playbackRate: Double = 1.0
    var volume: Double = 1.0
    var isMuted = false

    var loadCount = 0
    var loadedURL: URL?
    var loadedHeaders: [String: String] = [:]
    var loadedStartTime: TimeInterval = 0
    var playCount = 0
    var pauseCount = 0
    var stopCount = 0
    var seekCalls: [TimeInterval] = []
    var seekCompletions: [(Bool) -> Void] = []
    var expectedFileSizes: [Int64] = []
    var aspectModes: [PlayerAspectMode] = []
    var selectedAudioTrackIDs: [String] = []
    var selectedSubtitleTracks: [PlayerTrack?] = []
    var refreshEmbeddedCount = 0
    var pipStates: [Bool] = []

    func load(url: URL, headers: [String: String], startTime: TimeInterval) {
        loadCount += 1
        loadedURL = url
        loadedHeaders = headers
        loadedStartTime = startTime
        currentTime = startTime
        duration = 0
        isPlaying = false
    }

    func play() {
        playCount += 1
        isPlaying = true
    }

    func pause() {
        pauseCount += 1
        isPlaying = false
    }

    func seek(to time: TimeInterval) {
        seekCalls.append(time)
        currentTime = time
    }

    func seek(to time: TimeInterval, completion: @escaping (Bool) -> Void) {
        seek(to: time)
        seekCompletions.append(completion)
    }

    func completeLastSeek(_ finished: Bool) {
        guard !seekCompletions.isEmpty else { return }
        let completion = seekCompletions.removeLast()
        completion(finished)
    }

    func setExpectedFileSize(_ byteCount: Int64) {
        expectedFileSizes.append(byteCount)
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        aspectModes.append(mode)
    }

    func selectAudioTrack(_ track: PlayerTrack) {
        selectedAudioTrackIDs.append(track.id)
    }

    func selectSubtitleTrack(_ track: PlayerTrack?) {
        selectedSubtitleTracks.append(track)
    }

    func refreshEmbeddedSubtitle() {
        refreshEmbeddedCount += 1
    }

    func setPictureInPictureEnabled(_ enabled: Bool) {
        pipStates.append(enabled)
    }

    func stop() {
        stopCount += 1
        isPlaying = false
    }
}

private final class RedrawCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

@MainActor
final class PlayerControllerTests: XCTestCase {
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

    private func waitUntil(
        timeout: TimeInterval = 2.5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func makeProfileManager() async throws -> ProfileManager {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        return try await TorrentTestSupport.makeProfileManager(baseDirectory: storeDirectory)
    }

    private func makeCache(
        engine: FakeTorrentEngine,
        profileManager: ProfileManager
    ) async throws -> StreamCacheManager {
        let cacheDirectory = try makeDirectory("cache-\(UUID().uuidString)")
        return StreamCacheManager(
            engine: engine,
            profileManager: profileManager,
            cacheDirectory: cacheDirectory
        )
    }

    private func makeKeepAlive() -> (BackgroundDownloadKeepAlive, SpySilentAudioDriver) {
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        return (keepAlive, driver)
    }

    private func directStream(
        id: String = "direct-1",
        url: String = "https://cdn.example.com/movie.mp4",
        headers: [String: String] = [:]
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: "1080p Direct",
            source: .direct(url: URL(string: url)!),
            quality: "1080p",
            headers: headers
        )
    }

    private func ranked(
        _ stream: Vesper.Stream,
        isLocalDownload: Bool = false
    ) -> RankedStream {
        RankedStream(
            stream: stream,
            guardDecision: .allowed,
            isLocalDownload: isLocalDownload,
            score: 1_000
        )
    }

    private func makeTitle(
        imdbID: String? = nil,
        malID: Int? = nil,
        kind: TitleKind = .movie,
        runtimeMinutes: Int? = 120
    ) -> Title {
        Title(
            tmdbID: 550,
            externalIDs: ExternalIDs(imdbID: imdbID, malID: malID),
            name: "Test Title",
            kind: kind,
            runtimeMinutes: runtimeMinutes
        )
    }

    // MARK: - Lifecycle / Keep-Alive

    func testBackgroundKeepAliveSuspendsOnStartAndResumesOnClose() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, driver) = makeKeepAlive()
        keepAlive.hasActiveDownloads = true
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertTrue(driver.isRunning)
        let startCountBefore = driver.startCount

        let stream = directStream(headers: ["Referer": "https://nuvio.example/"])
        let engine = MockPlayerEngine()
        let controller = PlayerController(
            title: makeTitle(),
            initialStream: ranked(stream),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            torrentPollInterval: 0.01
        )
        controller.attachEngine(engine)
        await controller.start()

        XCTAssertTrue(controller.isStarted)
        XCTAssertTrue(keepAlive.isSuspendedForVideoPlayback)
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(engine.loadedURL, URL(string: "https://cdn.example.com/movie.mp4"))
        XCTAssertEqual(engine.loadedHeaders["Referer"], "https://nuvio.example/")
        XCTAssertEqual(controller.playbackURL, URL(string: "https://cdn.example.com/movie.mp4"))

        await controller.close()

        XCTAssertTrue(controller.isClosed)
        XCTAssertFalse(keepAlive.isSuspendedForVideoPlayback)
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertTrue(driver.isRunning)
        XCTAssertGreaterThan(driver.startCount, startCountBefore)
        XCTAssertGreaterThanOrEqual(engine.stopCount, 1)
    }

    // MARK: - P2P Torrent streaming

    func testP2PTorrentPreparationLiveStatsAndStopOnSwitchAndClose() async throws {
        let torrentEngine = FakeTorrentEngine()
        let fileA = TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 1_000_000_000)
        let fileB = TorrentFile(index: 0, name: "Movie.2024.2160p.mkv", length: 2_000_000_000)
        await torrentEngine.configure(files: [fileA], totalBytes: 1_000_000_000)

        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()

        let hashA = String(repeating: "a", count: 40)
        let hashB = String(repeating: "b", count: 40)
        let streamA = TorrentTestSupport.torrentStream(
            id: "torrent-a",
            infoHash: hashA,
            quality: "1080p"
        )
        let streamB = TorrentTestSupport.torrentStream(
            id: "torrent-b",
            infoHash: hashB,
            quality: "2160p"
        )
        let rankedA = ranked(streamA)
        let rankedB = ranked(streamB)

        let controller = PlayerController(
            title: makeTitle(),
            initialStream: rankedA,
            availableStreams: [rankedA, rankedB],
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            torrentEngine: torrentEngine,
            torrentPollInterval: 0.01
        )
        controller.attachEngine(mock)
        await controller.start()

        let added = await torrentEngine.addedTorrents
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(controller.activeTorrentID, 1)
        XCTAssertTrue(controller.isStreamingTorrent)
        XCTAssertEqual(controller.playbackURL?.host, "127.0.0.1")
        XCTAssertEqual(
            controller.playbackURL?.absoluteString,
            "http://127.0.0.1:45678/torrents/1/stream/0"
        )
        XCTAssertEqual(mock.loadedStartTime, 0, accuracy: 0.0001)

        // Live torrent stats polling picks up status changes.
        await torrentEngine.setStatus(
            TorrentStatus(
                id: 1,
                infoHash: hashA,
                name: "Movie 1080p",
                state: "live",
                paused: false,
                finished: false,
                progressBytes: 500,
                totalBytes: 1_000,
                uploadedBytes: 1_000,
                downloadSpeedBps: 250_000,
                uploadSpeedBps: 12_500,
                livePeers: 7,
                seenPeers: 11,
                error: nil,
                outputFolder: "",
                files: [fileA]
            )
        )
        let sawStats = await waitUntil {
            controller.torrentStats?.downloadSpeedBps == 250_000
        }
        XCTAssertTrue(sawStats)
        XCTAssertEqual(controller.torrentStats?.livePeers, 7)
        XCTAssertEqual(controller.torrentStats?.seenPeers, 11)
        XCTAssertEqual(controller.torrentStats?.bufferedPercent, 50)

        await torrentEngine.setStatus(
            TorrentStatus(
                id: 1,
                infoHash: hashA,
                name: "Movie 1080p",
                state: "live",
                paused: false,
                finished: false,
                progressBytes: 1_000,
                totalBytes: 1_000,
                uploadedBytes: 1_000,
                downloadSpeedBps: 300_000,
                uploadSpeedBps: 12_500,
                livePeers: 9,
                seenPeers: 15,
                error: nil,
                outputFolder: "",
                files: [fileA]
            )
        )
        let sawUpdated = await waitUntil {
            controller.torrentStats?.bufferedPercent == 100
        }
        XCTAssertTrue(sawUpdated)
        XCTAssertEqual(controller.torrentStats?.livePeers, 9)

        // Switch mid-playback: exact timestamp preserved and old torrent stopped.
        await torrentEngine.configure(files: [fileB], totalBytes: 2_000_000_000)
        mock.currentTime = 123.4
        await controller.switchStream(to: rankedB)

        let removalsAfterSwitch = await torrentEngine.removals
        XCTAssertEqual(removalsAfterSwitch.count, 1)
        XCTAssertEqual(removalsAfterSwitch.first?.torrentID, 1)
        XCTAssertEqual(removalsAfterSwitch.first?.deleteFiles, false)

        let addedAfterSwitch = await torrentEngine.addedTorrents
        XCTAssertEqual(addedAfterSwitch.count, 2)
        XCTAssertEqual(controller.activeTorrentID, 2)
        XCTAssertEqual(controller.currentStream.stream.id, "torrent-b")
        XCTAssertEqual(controller.currentTime, 123.4, accuracy: 0.0001)
        XCTAssertEqual(controller.resumeTime, 123.4, accuracy: 0.0001)
        XCTAssertEqual(mock.loadCount, 2)
        XCTAssertEqual(
            mock.loadedURL?.absoluteString,
            "http://127.0.0.1:45678/torrents/2/stream/0"
        )
        XCTAssertEqual(mock.loadedStartTime, 123.4, accuracy: 0.0001)

        await torrentEngine.setStatus(
            TorrentStatus(
                id: 2,
                infoHash: hashB,
                name: "Movie 2160p",
                state: "live",
                paused: false,
                finished: false,
                progressBytes: 1_500,
                totalBytes: 3_000,
                uploadedBytes: 0,
                downloadSpeedBps: 999_000,
                uploadSpeedBps: 1_000,
                livePeers: 3,
                seenPeers: 4,
                error: nil,
                outputFolder: "",
                files: [fileB]
            )
        )
        let sawNewStats = await waitUntil {
            controller.torrentStats?.downloadSpeedBps == 999_000
        }
        XCTAssertTrue(sawNewStats)
        XCTAssertEqual(controller.torrentStats?.bufferedPercent, 50)

        // Closing immediately stops seeding and stops torrent polling.
        await controller.close()
        let removalsAfterClose = await torrentEngine.removals
        XCTAssertEqual(removalsAfterClose.count, 2)
        XCTAssertEqual(removalsAfterClose.last?.torrentID, 2)
        XCTAssertEqual(removalsAfterClose.last?.deleteFiles, false)
        XCTAssertNil(controller.torrentStats)
        XCTAssertNil(controller.activeTorrentID)
        XCTAssertFalse(controller.isStreamingTorrent)
        let managed = try await torrentEngine.list()
        XCTAssertTrue(managed.isEmpty)
        // Buffered Stream Cache bytes remain for resumption.
        XCTAssertEqual(profileManager.streamCache.count, 2)
    }

    func testLocalCompletedDownloadPlaysDirectlyWithoutStreamCache() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let downloadsDirectory = try makeDirectory("downloads-\(UUID().uuidString)")
        let (keepAlive, _) = makeKeepAlive()

        let localFile = downloadsDirectory.appendingPathComponent("OfflineMovie.mp4")
        try Data("local-video-bytes".utf8).write(to: localFile)

        let title = makeTitle()
        let item = DownloadItem(
            titleID: title.id,
            episodeID: nil,
            displayName: "OfflineMovie.2024.1080p.mp4",
            outputPath: localFile.path,
            totalBytes: 17,
            downloadedBytes: 17,
            state: .completed,
            completedAt: Date()
        )
        try await profileManager.upsertDownload(item)

        let downloadManager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: torrentEngine,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory
        )
        let localStreams = downloadManager.localStreams(for: title.id, episodeID: nil)
        XCTAssertEqual(localStreams.count, 1)
        let localStream = try XCTUnwrap(localStreams.first)
        XCTAssertTrue(localStream.id.hasPrefix("download:"))
        let rankedLocal = ranked(localStream, isLocalDownload: true)
        XCTAssertTrue(rankedLocal.isLocalDownload)

        let mock = MockPlayerEngine()
        let controller = PlayerController(
            title: title,
            initialStream: rankedLocal,
            profileManager: profileManager,
            streamCacheManager: cache,
            downloadManager: downloadManager,
            backgroundKeepAlive: keepAlive,
            torrentEngine: torrentEngine,
            torrentPollInterval: 0.01
        )
        controller.attachEngine(mock)
        await controller.start()

        XCTAssertEqual(controller.playbackURL, localFile)
        XCTAssertEqual(mock.loadedURL, localFile)
        XCTAssertFalse(controller.isStreamingTorrent)
        XCTAssertNil(controller.activeTorrentID)
        XCTAssertNil(controller.torrentStats)
        let added = await torrentEngine.addedTorrents
        XCTAssertTrue(added.isEmpty, "Local Downloads must not touch the torrent engine")
        let urlCalls = await torrentEngine.streamURLCalls
        XCTAssertTrue(urlCalls.isEmpty)
        XCTAssertTrue(profileManager.streamCache.isEmpty)

        await controller.close()
        let removals = await torrentEngine.removals
        XCTAssertTrue(removals.isEmpty)
    }

    // MARK: - Watch Progress

    func testWatchProgressResumeAndPersistenceOnPeriodicPauseAndClose() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()

        let title = makeTitle(runtimeMinutes: 60)
        let target = WatchTarget.title(titleID: title.id)
        try await profileManager.recordWatchProgress(
            target: target,
            positionSeconds: 120,
            durationSeconds: 3600,
            isCompleted: false
        )

        let stream = directStream()
        let mock = MockPlayerEngine()
        let controller = PlayerController(
            title: title,
            initialStream: ranked(stream),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            torrentPollInterval: 0.01
        )
        controller.attachEngine(mock)
        await controller.start()

        XCTAssertEqual(controller.resumeTime, 120, accuracy: 0.0001)
        XCTAssertEqual(mock.loadedStartTime, 120, accuracy: 0.0001)
        XCTAssertEqual(controller.currentTime, 120, accuracy: 0.0001)
        XCTAssertEqual(controller.duration, 3600, accuracy: 0.0001)

        controller.play()
        XCTAssertTrue(controller.isPlaying)

        // Less than 10s of playback delta does not checkpoint.
        controller.updatePlaybackTime(125, duration: 3600)
        await controller.flushPendingProgressSave()
        XCTAssertEqual(savedPosition(profileManager, target: target), 120, accuracy: 0.0001)

        // 10s delta triggers a periodic checkpoint.
        controller.updatePlaybackTime(130, duration: 3600)
        await controller.flushPendingProgressSave()
        XCTAssertEqual(savedPosition(profileManager, target: target), 130, accuracy: 0.0001)

        controller.updatePlaybackTime(140, duration: 3600)
        await controller.flushPendingProgressSave()
        XCTAssertEqual(savedPosition(profileManager, target: target), 140, accuracy: 0.0001)

        // Pause persists immediately even without a 10s delta.
        controller.updatePlaybackTime(141, duration: 3600)
        await controller.pause()
        XCTAssertEqual(savedPosition(profileManager, target: target), 141, accuracy: 0.0001)
        XCTAssertEqual(mock.pauseCount, 1)
        XCTAssertFalse(controller.isPlaying)

        controller.updatePlaybackTime(150, duration: 3600)
        await controller.close()
        XCTAssertEqual(savedPosition(profileManager, target: target), 150, accuracy: 0.0001)
    }

    func testCompletedWatchProgressDoesNotResume() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()

        let title = makeTitle(runtimeMinutes: 60)
        try await profileManager.recordWatchProgress(
            target: .title(titleID: title.id),
            positionSeconds: 900,
            durationSeconds: 3600,
            isCompleted: true
        )

        let mock = MockPlayerEngine()
        let controller = PlayerController(
            title: title,
            initialStream: ranked(directStream()),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive
        )
        controller.attachEngine(mock)
        await controller.start()

        XCTAssertEqual(controller.resumeTime, 0)
        XCTAssertEqual(controller.currentTime, 0)
        XCTAssertEqual(mock.loadedStartTime, 0)
    }

    // MARK: - Skip Segments

    private func makeEpisodeController(
        profileManager: ProfileManager,
        cache: StreamCacheManager,
        keepAlive: BackgroundDownloadKeepAlive,
        mock: MockPlayerEngine
    ) -> PlayerController {
        let title = Title(
            tmdbID: 1396,
            externalIDs: ExternalIDs(imdbID: "tt0903747"),
            name: "Breaking Bad",
            kind: .series,
            runtimeMinutes: 47
        )
        let episode = Episode(
            titleID: title.id,
            seasonNumber: 1,
            episodeNumber: 1,
            name: "Pilot",
            runtimeMinutes: 24
        )
        let resolver = SkipSegmentResolver(
            introDB: IntroDBClient(session: MockURLProtocol.makeSession()),
            aniSkip: AniSkipClient(session: MockURLProtocol.makeSession())
        )
        let controller = PlayerController(
            title: title,
            episode: episode,
            initialStream: ranked(directStream()),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            skipSegmentResolver: resolver,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            subtitleSession: MockURLProtocol.makeSession(),
            torrentPollInterval: 0.01
        )
        controller.attachEngine(mock)
        return controller
    }

    private func setIntroDBSegmentsHandler() {
        MockURLProtocol.setHandler { request in
            if request.url.host == "api.introdb.app" {
                return .json("""
                {
                  "imdb_id": "tt0903747",
                  "media_type": "tv",
                  "season": 1,
                  "episode": 1,
                  "recap": null,
                  "intro": {"start_sec": 10, "end_sec": 60},
                  "outro": {"start_sec": 1300, "end_sec": 1400}
                }
                """)
            }
            return .json("{}", status: 404)
        }
    }

    private func disableAutoSkip(on profileManager: ProfileManager) async throws {
        var profile = try XCTUnwrap(profileManager.activeProfile)
        profile.playbackPreferences.autoSkipIntro = false
        profile.playbackPreferences.autoSkipRecap = false
        profile.playbackPreferences.autoSkipOutro = false
        try await profileManager.updateProfile(profile)
    }

    func testSkipSegmentDetectionAndManualSkip() async throws {
        setIntroDBSegmentsHandler()
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        try await disableAutoSkip(on: profileManager)
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()

        let controller = makeEpisodeController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock
        )
        await controller.start()

        XCTAssertEqual(controller.skipSegments.count, 2)
        let intro = try XCTUnwrap(controller.skipSegments.first { $0.kind == .intro })
        XCTAssertEqual(intro.startTime, 10, accuracy: 0.0001)
        XCTAssertEqual(intro.endTime, 60, accuracy: 0.0001)
        XCTAssertEqual(controller.watchTarget, .episode(titleID: controller.title.id, seasonNumber: 1, episodeNumber: 1))

        controller.updatePlaybackTime(5, duration: 1440)
        XCTAssertNil(controller.activeSkipSegment)

        controller.updatePlaybackTime(30, duration: 1440)
        XCTAssertEqual(controller.activeSkipSegment?.id, intro.id)
        XCTAssertTrue(controller.handledSkipSegmentIDs.isEmpty)

        controller.skipActiveSegment()
        XCTAssertEqual(controller.currentTime, 60, accuracy: 0.0001)
        XCTAssertNil(controller.activeSkipSegment)
        XCTAssertTrue(controller.handledSkipSegmentIDs.contains(intro.id))
        XCTAssertEqual(mock.seekCalls.last ?? 0, 60, accuracy: 0.0001)
    }

    func testAutoSkipRunsOncePerSegmentAndShowsButtonWhenScrubbedBack() async throws {
        setIntroDBSegmentsHandler()
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        // Default PlaybackPreferences auto-skip intro and recap, not outro.
        XCTAssertEqual(profileManager.activeProfile?.playbackPreferences.autoSkipIntro, true)
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()

        let controller = makeEpisodeController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock
        )
        await controller.start()
        let intro = try XCTUnwrap(controller.skipSegments.first { $0.kind == .intro })

        controller.updatePlaybackTime(30, duration: 1440)
        XCTAssertEqual(controller.currentTime, 60, accuracy: 0.0001)
        XCTAssertNil(controller.activeSkipSegment)
        XCTAssertTrue(controller.autoSkippedSegmentIDs.contains(intro.id))
        XCTAssertTrue(controller.handledSkipSegmentIDs.contains(intro.id))
        let seekCountAfterAutoSkip = mock.seekCalls.count
        XCTAssertEqual(seekCountAfterAutoSkip, 1)
        XCTAssertEqual(mock.seekCalls.last ?? 0, 60, accuracy: 0.0001)

        // Let the Auto-Skip seek land before the viewer scrubs back.
        controller.updatePlaybackTime(60, duration: 1440)
        XCTAssertNil(controller.pendingSeekTarget)

        // The viewer scrubs back into the intro: the Skip button shows, but
        // Auto-Skip does not run again and trap them in a loop.
        controller.updatePlaybackTime(35, duration: 1440)
        XCTAssertEqual(controller.currentTime, 35, accuracy: 0.0001)
        XCTAssertEqual(controller.activeSkipSegment?.id, intro.id)
        XCTAssertEqual(mock.seekCalls.count, seekCountAfterAutoSkip)

        controller.updatePlaybackTime(45, duration: 1440)
        XCTAssertEqual(controller.currentTime, 45, accuracy: 0.0001)
        XCTAssertEqual(controller.activeSkipSegment?.id, intro.id)
        XCTAssertEqual(mock.seekCalls.count, seekCountAfterAutoSkip)

        // Manual Skip still works after scrubbing back.
        controller.skipActiveSegment()
        XCTAssertEqual(controller.currentTime, 60, accuracy: 0.0001)
        XCTAssertEqual(mock.seekCalls.count, seekCountAfterAutoSkip + 1)
    }

    func testEmbeddedChapterTitlesMapToSkipSegments() {
        let chapters = [
            PlayerChapter(startTime: 0, endTime: 25, title: "Recap"),
            PlayerChapter(startTime: 25, endTime: 115, title: "Opening"),
            PlayerChapter(startTime: 600, endTime: 700, title: "Chapter 2"),
            PlayerChapter(startTime: 1300, endTime: 1400, title: "End Credits"),
        ]
        let segments = PlayerController.skipSegments(from: chapters, targetID: "tmdb:550")
        XCTAssertEqual(segments.map(\.kind), [.recap, .intro, .outro])
        XCTAssertEqual(segments[0].startTime, 0)
        XCTAssertEqual(segments[1].endTime, 115)
        XCTAssertEqual(segments[2].startTime, 1300)
        XCTAssertEqual(segments[2].source, "Embedded Chapters")
        XCTAssertEqual(segments[2].targetID, "tmdb:550")
    }

    // MARK: - Next Episode prompt

    func testNextEpisodePromptNearEndAndDuringOutro() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()

        let title = Title(
            tmdbID: 1396,
            name: "Breaking Bad",
            kind: .series,
            runtimeMinutes: 47
        )
        let episode = Episode(
            titleID: title.id,
            seasonNumber: 1,
            episodeNumber: 1,
            name: "Pilot",
            runtimeMinutes: 24
        )
        let nextEpisode = Episode(
            titleID: title.id,
            seasonNumber: 1,
            episodeNumber: 2,
            name: "Cat's in the Bag...",
            runtimeMinutes: 24
        )
        let chapters = [PlayerChapter(startTime: 1300, endTime: 1400, title: "Outro")]

        let mock = MockPlayerEngine()
        let controller = PlayerController(
            title: title,
            episode: episode,
            nextEpisode: nextEpisode,
            initialStream: ranked(directStream()),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            subtitleSession: MockURLProtocol.makeSession()
        )
        controller.attachEngine(mock)
        await controller.ingestChapters(chapters)
        await controller.start()

        XCTAssertEqual(controller.skipSegments.map(\.kind), [.outro])

        controller.updatePlaybackTime(100, duration: 1440)
        XCTAssertFalse(controller.shouldShowNextEpisodePrompt)

        // What the player shows with hidden controls must not change with
        // every tick, or the whole film is spent redrawing it.
        let redraws = RedrawCounter()
        withObservationTracking {
            _ = controller.shouldShowNextEpisodePrompt
            _ = controller.activeSkipSegment
            _ = controller.activeSubtitleText
            _ = controller.embeddedSubtitleDisplay
            _ = controller.isWaitingForVideo
            _ = controller.waitingText
            _ = controller.effectiveDuration
            _ = controller.isNearEnd
            _ = controller.didReachEnd
            _ = controller.errorMessage
            _ = controller.isPlaying
        } onChange: {
            redraws.add()
        }
        controller.updatePlaybackTime(100.25, duration: 1440)
        controller.updateBufferedTime(160)
        controller.updatePlaybackTime(100.5, duration: 1440)
        XCTAssertEqual(redraws.count, 0)

        // During the outro Skip Segment, even with >30s remaining.
        controller.updatePlaybackTime(1310, duration: 1440)
        XCTAssertEqual(controller.activeSkipSegment?.kind, .outro)
        XCTAssertTrue(controller.shouldShowNextEpisodePrompt)

        // After the outro, not yet in the last 30 seconds.
        controller.updatePlaybackTime(1400, duration: 1440)
        XCTAssertNil(controller.activeSkipSegment)
        XCTAssertFalse(controller.shouldShowNextEpisodePrompt)

        // Last 30 seconds surfaces the prompt.
        controller.updatePlaybackTime(1415, duration: 1440)
        XCTAssertTrue(controller.shouldShowNextEpisodePrompt)
        XCTAssertEqual(controller.nextEpisodeCountdown, 25, accuracy: 0.0001)
        await controller.close()

        // Without a next Episode, the prompt never surfaces.
        let mockNoNext = MockPlayerEngine()
        let noNextController = PlayerController(
            title: title,
            episode: episode,
            nextEpisode: nil,
            initialStream: ranked(directStream(id: "direct-2", url: "https://cdn.example.com/ep2.mp4")),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            subtitleSession: MockURLProtocol.makeSession()
        )
        noNextController.attachEngine(mockNoNext)
        await noNextController.ingestChapters(chapters)
        await noNextController.start()
        noNextController.updatePlaybackTime(1415, duration: 1440)
        XCTAssertFalse(noNextController.shouldShowNextEpisodePrompt)
        await noNextController.close()
    }

    func testNextEpisodeIsNotOfferedWhenThePreferenceIsOff() async throws {
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: FakeTorrentEngine(), profileManager: profileManager)
        let title = makeTitle(kind: .series)
        let controller = PlayerController(
            title: title,
            episode: Episode(titleID: title.id, seasonNumber: 1, episodeNumber: 1, name: "One"),
            nextEpisode: Episode(titleID: title.id, seasonNumber: 1, episodeNumber: 2, name: "Two"),
            initialStream: ranked(directStream()),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: makeKeepAlive().0,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            subtitleSession: MockURLProtocol.makeSession()
        )
        controller.attachEngine(MockPlayerEngine())
        await controller.start()
        controller.updatePlaybackTime(1415, duration: 1440)
        XCTAssertTrue(controller.shouldShowNextEpisodePrompt)

        var profile = try XCTUnwrap(profileManager.activeProfile)
        profile.playbackPreferences.autoPlayNextEpisode = false
        try await profileManager.updateProfile(profile)
        XCTAssertFalse(controller.shouldShowNextEpisodePrompt)
        await controller.close()
    }

    // MARK: - The end, and a Stream that stopped

    func testEndIsReachedOnceAndWatchAgainStartsFromTheBeginning() async throws {
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: FakeTorrentEngine(), profileManager: profileManager)
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager, cache: cache, keepAlive: makeKeepAlive().0, mock: mock
        )
        await controller.start()
        controller.updatePlaybackTime(7000, duration: 7200)
        XCTAssertFalse(controller.isNearEnd)
        controller.updatePlaybackTime(7150, duration: 7200)
        XCTAssertTrue(controller.isNearEnd)
        XCTAssertFalse(controller.didReachEnd)

        await controller.handlePlaybackEnded()
        XCTAssertTrue(controller.didReachEnd)
        XCTAssertFalse(controller.isWaitingForVideo)

        controller.watchAgain()
        XCTAssertFalse(controller.didReachEnd)
        XCTAssertEqual(mock.seekCalls.last, 0)
        XCTAssertTrue(mock.isPlaying)
        await controller.close()
    }

    func testTryTheNextOneSkipsStreamsThatFailedOrCannotPlay() async throws {
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: FakeTorrentEngine(), profileManager: profileManager)
        func stream(_ name: String) -> RankedStream {
            ranked(directStream(id: name, url: "https://cdn.example.com/\(name).mkv"))
        }
        let first = stream("a"), second = stream("b"), fourth = stream("d")
        let blocked = RankedStream(
            stream: directStream(id: "c", url: "https://cdn.example.com/c.mkv"),
            guardDecision: .blocked(.vpnRequired),
            isLocalDownload: false,
            score: 900
        )
        let mock = MockPlayerEngine()
        let controller = PlayerController(
            title: makeTitle(),
            initialStream: first,
            availableStreams: [first, second, blocked, fourth],
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: makeKeepAlive().0,
            maxRecoveryAttempts: 0
        )
        controller.attachEngine(mock)
        await controller.start()
        controller.updatePlaybackTime(120, duration: 7200)
        controller.handlePlaybackError("Server returned 403 Forbidden")
        XCTAssertEqual(controller.errorKind, .accessDenied)
        XCTAssertTrue(controller.hasPlayedVideo)
        XCTAssertEqual(controller.nextStreamToTry?.stream.id, second.stream.id)

        await controller.tryNextStream()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(mock.loadedStartTime, 120)
        controller.handlePlaybackError("Server returned 404 Not Found")
        XCTAssertEqual(controller.nextStreamToTry?.stream.id, fourth.stream.id)

        await controller.tryNextStream()
        controller.handlePlaybackError("Server returned 404 Not Found")
        XCTAssertNil(controller.nextStreamToTry)
        await controller.close()
    }

    func testLoadingInTheMiddleOfAVideoCountsAsWaiting() async throws {
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: FakeTorrentEngine(), profileManager: profileManager)
        let controller = makePlaybackController(
            profileManager: profileManager, cache: cache, keepAlive: makeKeepAlive().0, mock: MockPlayerEngine()
        )
        await controller.start()
        controller.updatePlaybackTime(120, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertFalse(controller.isWaitingForVideo)
        controller.handleEngineState(isPlaying: true, isBuffering: true)
        XCTAssertTrue(controller.isWaitingForVideo)
        await controller.close()
    }

    // MARK: - Buffered progress, coalesced seek & weak-network recovery

    private func makePlaybackController(
        profileManager: ProfileManager,
        cache: StreamCacheManager,
        keepAlive: BackgroundDownloadKeepAlive,
        mock: MockPlayerEngine,
        runtimeMinutes: Int? = 120,
        seekCoalesceInterval: TimeInterval = 0.22,
        recoveryBackoffBase: TimeInterval = 1.0,
        maxRecoveryAttempts: Int = 2
    ) -> PlayerController {
        let controller = PlayerController(
            title: makeTitle(runtimeMinutes: runtimeMinutes),
            initialStream: ranked(directStream()),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            torrentPollInterval: 0.01,
            seekCoalesceInterval: seekCoalesceInterval,
            recoveryBackoffBase: recoveryBackoffBase,
            maxRecoveryAttempts: maxRecoveryAttempts
        )
        controller.attachEngine(mock)
        return controller
    }

    func testUpdateBufferedTimeClampsToCurrentTimeAndDuration() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 100
        )
        await controller.start()

        XCTAssertEqual(controller.bufferedTime, 0, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedAheadSeconds, 0, accuracy: 0.0001)
        XCTAssertEqual(controller.bufferedTimeFraction, 0, accuracy: 0.0001)

        controller.updatePlaybackTime(100, duration: 6000)
        controller.updateBufferedTime(142)
        XCTAssertEqual(controller.bufferedTime, 142, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedAheadSeconds, 42, accuracy: 0.0001)
        XCTAssertEqual(controller.bufferedTimeFraction, 142.0 / 6000.0, accuracy: 0.000001)

        // A buffered edge behind the playhead clamps up to currentTime.
        controller.updateBufferedTime(60)
        XCTAssertEqual(controller.bufferedTime, 100, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedAheadSeconds, 0, accuracy: 0.0001)

        // A buffered edge beyond the duration clamps to effectiveDuration.
        controller.updateBufferedTime(99_999)
        XCTAssertEqual(controller.bufferedTime, 6000, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedAheadSeconds, 5900, accuracy: 0.0001)
        XCTAssertEqual(controller.bufferedTimeFraction, 1, accuracy: 0.0001)

        // Playback advancing into the cached range keeps the edge ahead of the playhead.
        controller.updatePlaybackTime(250, duration: 6000)
        XCTAssertEqual(controller.bufferedTime, 6000, accuracy: 0.0001)
        XCTAssertEqual(controller.cachedAheadSeconds, 5750, accuracy: 0.0001)
        XCTAssertEqual(controller.bufferedTimeFraction, 1, accuracy: 0.0001)

        await controller.close()
        XCTAssertEqual(controller.bufferedTime, 0, accuracy: 0.0001)
    }

    func testRapidRelativeSeeksCoalesceIntoSingleEngineSeek() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            seekCoalesceInterval: 0.06
        )
        await controller.start()
        controller.updatePlaybackTime(100, duration: 7200)
        controller.play()

        // Three rapid +10s taps inside the coalesce window accumulate to +30s.
        controller.seek(by: 10)
        controller.seek(by: 10)
        controller.seek(by: 10)

        XCTAssertEqual(controller.currentTime, 130, accuracy: 0.0001)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 130, accuracy: 0.0001)
        XCTAssertTrue(mock.seekCalls.isEmpty, "Coalesced seek must wait for the debounce window")

        let firedOnce = await waitUntil(timeout: 1.0) { mock.seekCalls.count == 1 }
        XCTAssertTrue(firedOnce)
        // Allow extra time to prove no trailing duplicate seeks are emitted.
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(mock.seekCalls.count, 1)
        XCTAssertEqual(mock.seekCalls.first ?? -1, 130, accuracy: 0.0001)
        // Still flagged in flight until the engine reports arrival near the target.
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 130, accuracy: 0.0001)

        controller.updatePlaybackTime(130, duration: 7200)
        XCTAssertNil(controller.pendingSeekTarget)

        // A later tap starts from the new position.
        controller.seek(by: -10)
        XCTAssertEqual(controller.currentTime, 120, accuracy: 0.0001)
        let firedSecond = await waitUntil(timeout: 1.0) { mock.seekCalls.count == 2 }
        XCTAssertTrue(firedSecond)
        XCTAssertEqual(mock.seekCalls.last ?? -1, 120, accuracy: 0.0001)

        // An immediate scrubber seek cancels a queued coalesced seek.
        controller.seek(by: 10)
        controller.seek(to: 300)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(controller.currentTime, 300, accuracy: 0.0001)
        XCTAssertEqual(mock.seekCalls.count, 3)
        XCTAssertEqual(mock.seekCalls.last ?? -1, 300, accuracy: 0.0001)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 300, accuracy: 0.0001)

        await controller.close()
    }

    /// Where nothing has to be fetched there is no reason to wait for more taps.
    func testATapInsideTheCachedPartJumpsRightAway() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            seekCoalesceInterval: 0.2
        )
        await controller.start()
        controller.updatePlaybackTime(100, duration: 7200)
        controller.play()
        controller.updateStreamCachedTimes([50...200])

        controller.seek(by: 10)
        XCTAssertEqual(mock.seekCalls, [110])
        // Further quick taps still become one jump.
        controller.seek(by: 10)
        controller.seek(by: 10)
        XCTAssertEqual(mock.seekCalls, [110])
        let jumped = await waitUntil(timeout: 1.0) { mock.seekCalls.count == 2 }
        XCTAssertTrue(jumped)
        XCTAssertEqual(mock.seekCalls, [110, 130])

        // Outside of it the tap waits as before.
        controller.updatePlaybackTime(130, duration: 7200)
        try? await Task.sleep(nanoseconds: 250_000_000)
        controller.updateStreamCachedTimes([50...135])
        controller.seek(by: 10)
        XCTAssertEqual(mock.seekCalls.count, 2)

        await controller.close()
    }

    func testSeekByWithZeroCoalesceIntervalIsImmediate() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            seekCoalesceInterval: 0
        )
        await controller.start()
        controller.updatePlaybackTime(40, duration: 7200)

        controller.seek(by: 10)
        XCTAssertEqual(mock.seekCalls.count, 1)
        XCTAssertEqual(mock.seekCalls.last ?? -1, 50, accuracy: 0.0001)
        XCTAssertEqual(controller.currentTime, 50, accuracy: 0.0001)
        XCTAssertEqual(controller.pendingSeekTarget ?? -1, 50, accuracy: 0.0001)

        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertNil(controller.pendingSeekTarget)
        await controller.close()
    }

    func testTransientPlaybackErrorAutoRecoversTwiceThenSurfacesTerminalError() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            recoveryBackoffBase: 0.02
        )

        // Failures before playback has started never auto-recover.
        controller.handlePlaybackError("Early failure")
        XCTAssertFalse(controller.isRecoveringFromDrop)
        let earlyFailure = PlaybackErrorMapper.presentation(forTechnicalMessage: "Early failure")
        XCTAssertEqual(controller.errorMessage, earlyFailure.message)
        XCTAssertEqual(controller.errorDetail, "Early failure")

        await controller.start()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(mock.loadCount, 1)

        controller.play()
        controller.updatePlaybackTime(240, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)

        // Transient drop: silent recovery reloads at currentTime after a backoff.
        controller.handlePlaybackError("The network connection was lost.")
        // Duplicate callbacks for the same drop must not consume extra attempts.
        controller.handlePlaybackError("The network connection was lost.")

        XCTAssertTrue(controller.isRecoveringFromDrop)
        XCTAssertNil(controller.errorMessage)
        XCTAssertTrue(controller.isBuffering)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(mock.loadCount, 1, "Reload waits for the recovery backoff")

        let retriedOnce = await waitUntil(timeout: 1.0) { mock.loadCount == 2 }
        XCTAssertTrue(retriedOnce)
        XCTAssertEqual(mock.loadedStartTime, 240, accuracy: 0.0001)
        XCTAssertEqual(mock.loadedURL, URL(string: "https://cdn.example.com/movie.mp4"))
        XCTAssertEqual(controller.currentTime, 240, accuracy: 0.0001)
        XCTAssertTrue(controller.isRecoveringFromDrop)

        // A second consecutive failure retries one more time.
        controller.handlePlaybackError("Connection reset by peer.")
        XCTAssertTrue(controller.isRecoveringFromDrop)
        XCTAssertNil(controller.errorMessage)
        let retriedTwice = await waitUntil(timeout: 1.0) { mock.loadCount == 3 }
        XCTAssertTrue(retriedTwice)
        XCTAssertEqual(mock.loadedStartTime, 240, accuracy: 0.0001)

        // The third failure exhausts the retry budget and surfaces the real error.
        controller.handlePlaybackError("Playback failed.")
        XCTAssertFalse(controller.isRecoveringFromDrop)
        XCTAssertFalse(controller.isBuffering)
        XCTAssertFalse(controller.isPlaying)
        let terminalFailure = PlaybackErrorMapper.presentation(forTechnicalMessage: "Playback failed.")
        XCTAssertEqual(controller.errorMessage, terminalFailure.message)
        XCTAssertEqual(controller.errorDetail, "Playback failed.")
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(mock.loadCount, 3, "No further reloads after the terminal error")

        await controller.close()
    }

    func testDropRecoveryClearsAndResetsAttemptsWhenPlaybackResumes() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            recoveryBackoffBase: 0.02
        )
        await controller.start()
        controller.play()
        controller.updatePlaybackTime(180, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)

        controller.handlePlaybackError("Wi-Fi dropped")
        XCTAssertTrue(controller.isRecoveringFromDrop)
        XCTAssertNil(controller.errorMessage)
        let retried = await waitUntil(timeout: 1.0) { mock.loadCount == 2 }
        XCTAssertTrue(retried)
        XCTAssertTrue(controller.isRecoveringFromDrop)

        // Playback resumes smoothly: recovery state clears and attempts reset.
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertFalse(controller.isRecoveringFromDrop)
        XCTAssertNil(controller.errorMessage)

        // A later drop gets a fresh retry budget.
        controller.updatePlaybackTime(200, duration: 7200)
        controller.handlePlaybackError("Wi-Fi dropped again")
        XCTAssertTrue(controller.isRecoveringFromDrop)
        XCTAssertNil(controller.errorMessage)
        let retriedAgain = await waitUntil(timeout: 1.0) { mock.loadCount == 3 }
        XCTAssertTrue(retriedAgain)
        XCTAssertEqual(mock.loadedStartTime, 200, accuracy: 0.0001)

        await controller.close()
        XCTAssertFalse(controller.isRecoveringFromDrop)
    }

    // MARK: - Error card & Try Again

    func testStickyErrorClearsAsSoonAsPlaybackActuallyRuns() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            maxRecoveryAttempts: 0
        )
        await controller.start()
        controller.play()
        controller.updatePlaybackTime(120, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)

        controller.handlePlaybackError("avformat can't open input")
        XCTAssertEqual(controller.errorMessage, PlaybackErrorKind.other.plainMessage)
        XCTAssertEqual(controller.errorDetail, "avformat can't open input")
        XCTAssertFalse((controller.errorMessage ?? "").contains("avformat"))

        // A playing-but-buffering callback is not proof playback recovered.
        controller.handleEngineState(isPlaying: true, isBuffering: true)
        XCTAssertNotNil(controller.errorMessage)

        // Playing and not buffering clears the card.
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(controller.errorDetail)

        // Time advancing also clears it, since engine state callbacks may lag.
        controller.handlePlaybackError("Connection refused")
        XCTAssertEqual(controller.errorMessage, PlaybackErrorKind.connectionRefused.plainMessage)
        controller.updatePlaybackTime(121, duration: 7200)
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(controller.errorDetail)

        // Repeating the same timestamp is not progress and leaves the card up.
        controller.handlePlaybackError("Connection refused")
        XCTAssertNotNil(controller.errorMessage)
        controller.updatePlaybackTime(121, duration: 7200)
        XCTAssertNotNil(controller.errorMessage)

        await controller.close()
        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(controller.errorDetail)
    }

    func testTryAgainRePreparesDirectStreamAtSamePosition() async throws {
        let torrentEngine = FakeTorrentEngine()
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let controller = makePlaybackController(
            profileManager: profileManager,
            cache: cache,
            keepAlive: keepAlive,
            mock: mock,
            runtimeMinutes: 120,
            maxRecoveryAttempts: 0
        )
        await controller.start()
        controller.play()
        controller.updatePlaybackTime(300, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)

        controller.handlePlaybackError("The request timed out.")
        XCTAssertEqual(controller.errorMessage, PlaybackErrorKind.timedOut.plainMessage)
        XCTAssertFalse(controller.isPlaying)

        await controller.retryPlayback()

        XCTAssertNil(controller.errorMessage)
        XCTAssertNil(controller.errorDetail)
        XCTAssertEqual(mock.loadCount, 2)
        XCTAssertEqual(mock.loadedURL, URL(string: "https://cdn.example.com/movie.mp4"))
        XCTAssertEqual(mock.loadedStartTime, 300, accuracy: 0.0001)
        XCTAssertEqual(controller.currentTime, 300, accuracy: 0.0001)
        XCTAssertEqual(mock.stopCount, 1)
        XCTAssertTrue(controller.isBuffering)
        XCTAssertFalse(controller.isPlaying)

        await controller.close()
    }

    func testTryAgainRePreparesTorrentStreamWithFreshURL() async throws {
        let torrentEngine = FakeTorrentEngine()
        await torrentEngine.setSuspendPausesTorrent(true)
        let file = TorrentFile(index: 0, name: "Movie.2024.1080p.mkv", length: 1_000_000_000)
        await torrentEngine.configure(files: [file], totalBytes: 1_000_000_000)
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: torrentEngine, profileManager: profileManager)
        let (keepAlive, _) = makeKeepAlive()
        let mock = MockPlayerEngine()
        let hash = String(repeating: "a", count: 40)
        let stream = TorrentTestSupport.torrentStream(id: "torrent-a", infoHash: hash)
        let rankedStream = ranked(stream)
        let controller = PlayerController(
            title: makeTitle(runtimeMinutes: 120),
            initialStream: rankedStream,
            availableStreams: [rankedStream],
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            torrentEngine: torrentEngine,
            torrentPollInterval: 0.01,
            recoveryBackoffBase: 0.02,
            maxRecoveryAttempts: 0
        )
        controller.attachEngine(mock)
        await controller.start()
        XCTAssertEqual(controller.activeTorrentID, 1)
        XCTAssertEqual(
            mock.loadedURL?.absoluteString,
            "http://127.0.0.1:45678/torrents/1/stream/0"
        )

        controller.play()
        controller.updatePlaybackTime(300, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)

        // After an engine restart the torrent has a new ID, so the old stream
        // URL must never be reused.
        await torrentEngine.simulateRestartPreservingTorrents()
        controller.handlePlaybackError("avformat can't open input")
        XCTAssertNotNil(controller.errorMessage)

        await controller.retryPlayback()

        let streamURLCalls = await torrentEngine.streamURLCalls
        XCTAssertEqual(streamURLCalls.map(\.torrentID), [1, 2])
        XCTAssertEqual(controller.activeTorrentID, 2)
        XCTAssertEqual(
            mock.loadedURL?.absoluteString,
            "http://127.0.0.1:45678/torrents/2/stream/0"
        )
        XCTAssertEqual(mock.loadedStartTime, 300, accuracy: 0.0001)
        XCTAssertEqual(controller.currentTime, 300, accuracy: 0.0001)
        XCTAssertNil(controller.errorMessage)
        let resumed = await torrentEngine.resumedTorrentIDs
        XCTAssertTrue(resumed.contains(2))

        await controller.close()
    }

    // MARK: - Torrent recovery

    private struct TorrentSession {
        let controller: PlayerController
        let cache: StreamCacheManager
        let engine: FakeTorrentEngine
        let profileManager: ProfileManager
    }

    private func startTorrentSession(
        mock: MockPlayerEngine,
        maxRecoveryAttempts: Int = 2,
        torrentStallLimit: TimeInterval = 90
    ) async throws -> TorrentSession {
        let engine = FakeTorrentEngine()
        await engine.setSuspendPausesTorrent(true)
        let profileManager = try await makeProfileManager()
        let cache = try await makeCache(engine: engine, profileManager: profileManager)
        let hash = String(repeating: "a", count: 40)
        let controller = PlayerController(
            title: makeTitle(runtimeMinutes: 120),
            initialStream: ranked(TorrentTestSupport.torrentStream(id: "torrent-a", infoHash: hash)),
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: makeKeepAlive().0,
            torrentEngine: engine,
            torrentPollInterval: 0.01,
            recoveryBackoffBase: 0.02,
            maxRecoveryAttempts: maxRecoveryAttempts,
            torrentStallLimit: torrentStallLimit
        )
        controller.attachEngine(mock)
        await controller.start()
        return TorrentSession(
            controller: controller, cache: cache, engine: engine, profileManager: profileManager
        )
    }

    func testTorrentThatFailsBeforeStartingRecoversWithFreshURL() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock)
        let controller = session.controller
        XCTAssertEqual(controller.currentTime, 0)

        await session.engine.simulateRestartPreservingTorrents()
        controller.handlePlaybackError("Connection refused")
        XCTAssertTrue(controller.isRecoveringFromDrop)
        XCTAssertNil(controller.errorMessage)

        let reloaded = await waitUntil { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(controller.activeTorrentID, 2)
        XCTAssertEqual(
            mock.loadedURL?.absoluteString,
            "http://127.0.0.1:45678/torrents/2/stream/0"
        )
        let pauses = await session.engine.pausedTorrentIDs
        XCTAssertTrue(pauses.isEmpty, "Recovery must not drop the torrent's peers")

        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertFalse(controller.isRecoveringFromDrop)
        await controller.close()
    }

    func testEngineRestartReloadsPlayingTorrentAtItsPosition() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock)
        let controller = session.controller
        controller.play()
        controller.updatePlaybackTime(640, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)

        await session.engine.simulateRestartPreservingTorrents()
        controller.handleTorrentEngineRestarted()
        // A second report of the same restart must not reload twice.
        controller.handleTorrentEngineRestarted()

        let reloaded = await waitUntil { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(mock.loadedStartTime, 640, accuracy: 0.0001)
        XCTAssertEqual(controller.activeTorrentID, 2)
        XCTAssertEqual(mock.pauseCount, 0)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(mock.loadCount, 2)
        await controller.close()
    }

    func testEngineRestartKeepsPausedTorrentPaused() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock)
        let controller = session.controller
        controller.play()
        controller.updatePlaybackTime(640, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        await controller.pause()
        let pausesBefore = mock.pauseCount

        await session.engine.simulateRestartPreservingTorrents()
        controller.handleTorrentEngineRestarted()

        let reloaded = await waitUntil { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(mock.pauseCount, pausesBefore + 1)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.isBuffering)

        // The paused frame is drawn again once the new engine is ready.
        controller.handleEngineReady(duration: 7200)
        XCTAssertEqual(mock.seekCalls, [640])
        XCTAssertEqual(mock.playCount, 1)
        await controller.close()
    }

    func testRecoveryInterruptedByCloseOrSwitchNeverLoadsOldTorrent() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock)
        session.controller.handlePlaybackError("Connection refused")
        await session.controller.close()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(mock.loadCount, 1)
        let closed = await session.engine.currentStatus(id: 1)
        XCTAssertEqual(closed?.paused, true)

        let otherMock = MockPlayerEngine()
        let other = try await startTorrentSession(mock: otherMock)
        other.controller.handleTorrentEngineRestarted()
        await other.controller.switchStream(to: ranked(directStream()))
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(otherMock.loadedURL, URL(string: "https://cdn.example.com/movie.mp4"))
        let switched = await other.engine.currentStatus(id: 1)
        XCTAssertEqual(switched?.paused, true)
        await other.controller.close()
    }

    private func updateTorrent(
        _ engine: FakeTorrentEngine,
        _ change: (inout TorrentStatus) -> Void
    ) async throws {
        var status = try requireValue(await engine.currentStatus(id: 1))
        change(&status)
        await engine.setStatus(status)
    }

    func testTorrentWithNoDataFailsWithAPlainMessageAndCanBeRetried() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock, torrentStallLimit: 0.15)
        let controller = session.controller

        let failed = await waitUntil { controller.errorMessage != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(controller.errorMessage, PlaybackErrorKind.noPeers.plainMessage)
        XCTAssertFalse(controller.isBuffering)
        XCTAssertFalse(controller.isRecoveringFromDrop)
        let stopped = await waitUntil { controller.activeTorrentID == nil }
        XCTAssertTrue(stopped)

        await controller.retryPlayback()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(mock.loadCount, 2)
        await controller.close()
    }

    func testTorrentStallClockRestartsOnAnySignOfData() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock, torrentStallLimit: 0.3)
        let controller = session.controller

        // Whole pieces arriving, then only speed, then a file check.
        for step in 1...8 {
            try await updateTorrent(session.engine) { $0.progressBytes = Int64(step) * 1_000 }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try await updateTorrent(session.engine) { $0.downloadSpeedBps = 2_000 }
        try? await Task.sleep(nanoseconds: 400_000_000)
        try await updateTorrent(session.engine) {
            $0.downloadSpeedBps = 0
            $0.state = "initializing"
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(controller.errorMessage)

        try await updateTorrent(session.engine) {
            $0.state = "live"
            $0.livePeers = 2
        }
        let failed = await waitUntil { controller.errorMessage != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(controller.errorMessage, PlaybackErrorKind.stalledTorrent.plainMessage)
        await controller.close()
    }

    func testTorrentStallClockIgnoresPausedAndPlayingStreams() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock, torrentStallLimit: 0.1)
        let controller = session.controller
        await controller.pause()
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(controller.errorMessage)

        controller.play()
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertNil(controller.errorMessage)
        await controller.close()
    }

    func testTorrentWaitDescriptionSaysWhatIsHappening() async throws {
        let mock = MockPlayerEngine()
        let session = try await startTorrentSession(mock: mock)
        let controller = session.controller
        XCTAssertEqual(controller.torrentWaitDescription, "Finding people sharing this video…")

        func expect(_ prefix: String, _ change: (inout TorrentStatus) -> Void) async throws {
            try await updateTorrent(session.engine, change)
            let matched = await waitUntil {
                controller.torrentWaitDescription?.hasPrefix(prefix) == true
            }
            XCTAssertTrue(matched, "\(prefix) vs \(controller.torrentWaitDescription ?? "nil")")
        }
        try await expect("Connected to 1 person") { $0.livePeers = 1 }
        try await expect("Downloading the first part") { $0.downloadSpeedBps = 2_000_000 }
        try await expect("Checking saved data") { $0.state = "initializing" }

        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertNil(controller.torrentWaitDescription)
        await controller.close()
    }

    func testPermanentFailuresAreNotRetriedForDirectStreams() async throws {
        for message in ["Server returned 403 Forbidden", "HTTP error 404", "Invalid data found when processing input"] {
            let profileManager = try await makeProfileManager()
            let cache = try await makeCache(engine: FakeTorrentEngine(), profileManager: profileManager)
            let mock = MockPlayerEngine()
            let controller = makePlaybackController(
                profileManager: profileManager,
                cache: cache,
                keepAlive: makeKeepAlive().0,
                mock: mock,
                runtimeMinutes: 120,
                recoveryBackoffBase: 0.01
            )
            await controller.start()
            controller.handlePlaybackError(message)
            XCTAssertFalse(controller.isRecoveringFromDrop, message)
            XCTAssertNotNil(controller.errorMessage, message)
            await controller.close()
        }
    }

    // MARK: - Helpers

    private func savedPosition(_ profileManager: ProfileManager, target: WatchTarget) -> TimeInterval {
        guard let profileID = profileManager.activeProfileID else { return -1 }
        return profileManager.watchProgress(for: profileID)
            .first(where: { $0.target == target })?
            .positionSeconds ?? -1
    }
}
