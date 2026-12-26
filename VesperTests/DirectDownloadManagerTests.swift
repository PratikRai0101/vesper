import XCTest
@testable import Vesper

@MainActor
final class DirectDownloadManagerTests: XCTestCase {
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

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func makeManager(
        profileManager: ProfileManager,
        downloadsDirectory: URL,
        transport: DirectDownloadTransport,
        engine: FakeTorrentEngine = FakeTorrentEngine(),
        keepAlive: BackgroundDownloadKeepAlive? = nil,
        p2pGuard: P2PNetworkGuard? = nil,
        availableDiskSpace: (() -> Int64?)? = nil,
        pollInterval: TimeInterval = 1.0,
        progressInterval: TimeInterval = 0.01,
        persistInterval: TimeInterval = 0.05,
        retryBaseDelay: TimeInterval = 0.01,
        restoreDrainDelay: TimeInterval = 0.02
    ) -> DownloadManager {
        DownloadManager(
            profileManager: profileManager,
            torrentEngine: engine,
            backgroundKeepAlive: keepAlive ?? BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            p2pGuard: p2pGuard,
            directTransport: transport,
            downloadsDirectory: downloadsDirectory,
            pollInterval: pollInterval,
            availableDiskSpace: availableDiskSpace,
            directProgressInterval: progressInterval,
            directPersistInterval: persistInterval,
            directRetryBaseDelay: retryBaseDelay,
            directRestoreDrainDelay: restoreDrainDelay
        )
    }

    private func makeProfileManager() async throws -> ProfileManager {
        try await TorrentTestSupport.makeProfileManager(
            baseDirectory: try makeDirectory("store-\(UUID().uuidString)")
        )
    }

    private func directStream(
        _ url: String,
        title: String = "Movie.2024.1080p.WEB-GRP",
        provider: String = "addon.one",
        quality: String = "1080p",
        sizeBytes: Int64? = nil,
        headers: [String: String] = [:]
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: "\(provider):\(title)",
            title: title,
            source: .direct(url: URL(string: url)!),
            providerKind: .addon,
            providerID: provider,
            quality: quality,
            sizeBytes: sizeBytes,
            headers: headers
        )
    }

    func testDirectDownloadsKeepVesperRunningAndAreHandedOverOtherwise() async throws {
        let transport = FakeDirectDownloadTransport()
        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let directory = try TorrentTestSupport.makeTemporaryDirectory("direct-keep-alive")
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = makeManager(
            profileManager: try await TorrentTestSupport.makeProfileManager(baseDirectory: directory),
            downloadsDirectory: directory.appendingPathComponent("Downloads", isDirectory: true),
            transport: transport,
            keepAlive: keepAlive
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://example.com/movie.mkv")!,
            titleID: "tmdb:29",
            displayName: "Movie"
        )
        XCTAssertTrue(keepAlive.isActive)
        manager.appActivityChanged(isActive: false)
        XCTAssertEqual(transport.suspensionRisks.last, false, "Vesper keeps running and downloads at full speed")

        keepAlive.isEnabled = false
        XCTAssertEqual(transport.suspensionRisks.last, true, "The system has to take over")
        manager.appActivityChanged(isActive: true)
        XCTAssertEqual(transport.suspensionRisks.last, false)

        keepAlive.isEnabled = true
        XCTAssertTrue(keepAlive.isActive)
        try await manager.pause(id: item.id)
        XCTAssertFalse(keepAlive.isActive)
    }

    func testProgressAndSpeedReachLiveStatsAndPersistedBytes() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:10",
            displayName: "Movie"
        )
        let start = Date()
        // 4,000 bytes in two seconds, with a report 50 ms after the first that
        // must not be read as 40,000 bytes a second.
        for (bytes, seconds) in [(Int64(1_000), 0.0), (3_000, 0.05), (4_000, 2.0)] {
            await transport.emitProgress(
                itemID: item.id,
                downloadedBytes: bytes,
                totalBytes: 10_000,
                timestamp: start.addingTimeInterval(seconds)
            )
        }
        let progressed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.downloadedBytes == 4_000
        }
        XCTAssertTrue(progressed)
        let live = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(live.totalBytes, 10_000)
        XCTAssertNotNil(manager.liveTransferStats[item.id])
        let speed = try XCTUnwrap(manager.liveTransferStats[item.id]?.downloadSpeedBps)
        XCTAssertTrue((1_500...2_000).contains(speed), "\(speed) bytes a second")
        let persisted = await waitUntil {
            profileManager.downloads.first(where: { $0.id == item.id })?.downloadedBytes == 4_000
        }
        XCTAssertTrue(persisted, "Progress should be persisted at most every few seconds")
        await transport.fail(itemID: item.id, reason: .network("stop"))
    }

    func testPauseWritesResumeDataOnDiskAndResumeUsesIt() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let resumeData = Data("range-resume-data".utf8)
        transport.pauseHandler = { itemID, task in
            DirectDownloadPauseOutcome(
                resumeData: resumeData,
                downloadedBytes: task?.downloadedBytes ?? 2_000,
                totalBytes: task?.totalBytes ?? 10_000
            )
        }
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:11",
            displayName: "Movie"
        )
        await transport.emitProgress(itemID: item.id, downloadedBytes: 2_000, totalBytes: 10_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 2_000 }

        try await manager.pause(id: item.id)
        let paused = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(paused.state, .paused)
        XCTAssertEqual(paused.downloadedBytes, 2_000)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertEqual(store.resumeData(for: item.id), resumeData)
        let backupText = String(decoding: try await profileManager.exportBackup(), as: UTF8.self)
        XCTAssertFalse(backupText.contains("range-resume-data"))

        try await manager.resume(id: item.id)
        let resumed = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(resumed.state, .downloading)
        let calls = transport.startCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.resumeData, resumeData)

        // A server that can't continue starts over without showing an error.
        await transport.fail(itemID: item.id, reason: .resumeFailed("range rejected"), wasResume: true)
        let restarted = await waitUntil {
            transport.startCalls.count == 3
                && manager.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(restarted, "Resume failure should retry from zero without an error")
        XCTAssertEqual(transport.startCalls.last?.resumeData, nil)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.errorMessage, nil)
        XCTAssertNil(store.resumeData(for: item.id))
        await transport.complete(itemID: item.id, data: Data("movie-bytes".utf8), fileName: "movie.mkv")
        _ = await waitUntil { manager.downloads.first?.state == .completed }
    }

    func testRestartWithTaskStillRunningAdoptsIt() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let first = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await first.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:12",
            displayName: "Movie"
        )
        transport.simulateRunningTask(itemID: item.id, downloadedBytes: 4_000, totalBytes: 10_000)

        let second = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        await second.refresh()
        let adopted = try XCTUnwrap(second.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(adopted.state, .downloading)
        XCTAssertEqual(adopted.downloadedBytes, 4_000)
        XCTAssertEqual(adopted.totalBytes, 10_000)
        XCTAssertEqual(transport.startCalls.count, 1, "An already running task must not start again")

        await transport.emitProgress(itemID: item.id, downloadedBytes: 8_000, totalBytes: 10_000)
        _ = await waitUntil { second.downloads.first?.downloadedBytes == 8_000 }
        await transport.complete(itemID: item.id, data: Data("done".utf8), fileName: "movie.mkv")
        let completed = await waitUntil { second.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
    }

    func testRestartWithNothingRunningStartsOverFromStoredSource() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let oldTransport = FakeDirectDownloadTransport()
        let first = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: oldTransport
        )
        let item = try await first.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:13",
            displayName: "Movie",
            headers: ["X-Token": "abc"]
        )
        await oldTransport.emitProgress(itemID: item.id, downloadedBytes: 3_000, totalBytes: 10_000)
        _ = await waitUntil { first.downloads.first?.downloadedBytes == 3_000 }
        // The app is killed: a new transport has no running tasks.
        let newTransport = FakeDirectDownloadTransport()
        let second = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: newTransport
        )
        await second.refresh()
        let restarted = await waitUntil {
            second.downloads.first(where: { $0.id == item.id })?.state == .downloading
                && newTransport.startCalls.count == 1
        }
        XCTAssertTrue(restarted)
        let call = try XCTUnwrap(newTransport.startCalls.first)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/movie")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-Token"), "abc")
        XCTAssertNil(call.resumeData)
        let current = try XCTUnwrap(second.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(current.downloadedBytes, 0, "Starting over from zero must not show old bytes")
        await newTransport.complete(itemID: item.id, data: Data("fresh".utf8), fileName: "movie.mkv")
        let completed = await waitUntil { second.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
    }

    func testExpiredLinkIsFoundAgainOnceAndContinues() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/old-signed")!,
            titleID: "tmdb:14",
            displayName: "Movie"
        )
        var resolverCalls = 0
        manager.streamResolver = { item, _ in
            resolverCalls += 1
            return DirectDownloadSource(
                itemID: item.id,
                url: URL(string: "https://cdn.example.com/new-signed")!,
                headers: ["X-Fresh": "yes"],
                displayName: item.displayName
            )
        }
        await transport.fail(itemID: item.id, reason: .wire(.expiredLink(403)))
        let restarted = await waitUntil {
            transport.startCalls.count == 2
                && manager.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(restarted)
        XCTAssertEqual(resolverCalls, 1)
        let call = try XCTUnwrap(transport.startCalls.last)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/new-signed")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-Fresh"), "yes")
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.downloadedBytes, 0)
        XCTAssertNil(manager.downloads.first(where: { $0.id == item.id })?.errorMessage)
        await transport.complete(itemID: item.id, data: Data("fresh-link".utf8), fileName: "movie.mkv")
        let completed = await waitUntil { manager.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
    }

    func testExpiredLinkAfterPauseStartsOverWithTheFreshLink() async throws {
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: try await makeProfileManager(),
            downloadsDirectory: try makeDirectory("downloads"),
            transport: transport
        )
        let stream = { (link: String) in
            Stream(
                id: link,
                title: "Movie 1080p",
                source: .direct(url: URL(string: link)!),
                providerID: "addon",
                quality: "1080p"
            )
        }
        let item = try await manager.enqueueDirectDownload(
            stream: stream("https://cdn.example.com/old-signed"),
            titleID: "tmdb:14",
            displayName: "Movie"
        )
        transport.pauseHandler = { _, _ in
            DirectDownloadPauseOutcome(resumeData: Data("old-url".utf8), downloadedBytes: 500, totalBytes: 1_000)
        }
        try await manager.pause(id: item.id)
        try await manager.resume(id: item.id)
        XCTAssertEqual(transport.startCalls.last?.resumeData, Data("old-url".utf8))

        manager.streamResolver = { item, previous in
            var fresh = previous
            fresh?.url = URL(string: "https://cdn.example.com/new-signed")!
            return fresh
        }
        await transport.fail(itemID: item.id, reason: .wire(.expiredLink(403)), wasResume: true)
        let restarted = await waitUntil { transport.startCalls.count == 3 }
        XCTAssertTrue(restarted)
        let call = try XCTUnwrap(transport.startCalls.last)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/new-signed")
        XCTAssertNil(call.resumeData, "Resume data still points at the expired link")
    }

    func testExpiredLinkNotFoundFailsAndTryAgainLooksAgain() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/old-signed")!,
            titleID: "tmdb:15",
            displayName: "Movie"
        )
        var resolverCalls = 0
        manager.streamResolver = { _, _ in
            resolverCalls += 1
            return nil
        }
        await transport.fail(itemID: item.id, reason: .wire(.expiredLink(403)))
        let failed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(failed)
        let message = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id })?.errorMessage)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("expired"))
        XCTAssertTrue(message.localizedCaseInsensitiveContains("Try again"))
        XCTAssertEqual(resolverCalls, 1)

        manager.streamResolver = { item, _ in
            resolverCalls += 1
            return DirectDownloadSource(
                itemID: item.id,
                url: URL(string: "https://cdn.example.com/retry-signed")!,
                headers: [:],
                displayName: item.displayName
            )
        }
        try await manager.resume(id: item.id)
        let retried = await waitUntil {
            transport.startCalls.count == 2
                && manager.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(retried)
        XCTAssertEqual(resolverCalls, 2)
        XCTAssertEqual(transport.startCalls.last?.request.url?.absoluteString, "https://cdn.example.com/retry-signed")
    }

    func testHLSIsRefusedPlainlyBeforeOrAfterResponse() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        do {
            _ = try await manager.enqueueDirectDownload(
                url: URL(string: "https://cdn.example.com/live/index.m3u8")!,
                titleID: "tmdb:16",
                displayName: "Live"
            )
            XCTFail("HLS playlists must be refused")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("HLS"))
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("playlist"))
        }
        XCTAssertTrue(manager.downloads.isEmpty)
        XCTAssertTrue(transport.startCalls.isEmpty)

        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/live/stream")!,
            titleID: "tmdb:17",
            displayName: "Live"
        )
        await transport.fail(itemID: item.id, reason: .wire(.hlsPlaylist))
        let failed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(failed)
        let message = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id })?.errorMessage)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("HLS"))

        try await manager.resume(id: item.id)
        _ = await waitUntil { transport.startCalls.count == 2 }
        await transport.fail(itemID: item.id, reason: .wire(.webPage))
        let htmlFailed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(htmlFailed)
        XCTAssertTrue(
            manager.downloads.first(where: { $0.id == item.id })?.errorMessage?
                .localizedCaseInsensitiveContains("web page") == true
        )
        try await manager.resume(id: item.id)
        _ = await waitUntil { transport.startCalls.count == 3 }
        await transport.fail(itemID: item.id, reason: .wire(.jsonBody))
        let jsonFailed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(jsonFailed)
        XCTAssertTrue(
            manager.downloads.first(where: { $0.id == item.id })?.errorMessage?
                .localizedCaseInsensitiveContains("data instead of a video") == true
        )
    }

    func testNoSpaceBeforeStartAndWhenSizeBecomesKnown() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        var available: Int64 = 400
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            availableDiskSpace: { available }
        )
        let stream = Stream(
            id: "direct",
            title: "Movie 1080p",
            source: .direct(url: URL(string: "https://cdn.example.com/movie")!),
            providerID: "addon.one",
            sizeBytes: 1_000
        )
        do {
            _ = try await manager.enqueueDirectDownload(
                stream: stream,
                titleID: "tmdb:18",
                displayName: "Movie"
            )
            XCTFail("Known size larger than free space must be refused before starting")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Not enough free space"))
            XCTAssertTrue(error.localizedDescription.contains("Free up"))
        }
        XCTAssertTrue(transport.startCalls.isEmpty)

        available = 1_000_000
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/unknown-size")!,
            titleID: "tmdb:19",
            displayName: "Unknown"
        )
        available = 300
        await transport.emitProgress(itemID: item.id, downloadedBytes: 0, totalBytes: 1_000)
        let failed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(failed)
        let message = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id })?.errorMessage)
        XCTAssertTrue(message.contains("Not enough free space"))
        XCTAssertTrue(message.contains("Free up"))
        XCTAssertEqual(transport.cancelledItemIDs.last, item.id)
    }

    func testQueueStartsThreePausesNextAndResumesInOrder() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        var items: [DownloadItem] = []
        for index in 1...4 {
            items.append(try await manager.enqueueDirectDownload(
                url: URL(string: "https://cdn.example.com/\(index)")!,
                titleID: "tmdb:\(20 + index)",
                displayName: "Movie \(index)"
            ))
        }
        XCTAssertEqual(items[0].state, .downloading)
        XCTAssertEqual(items[1].state, .downloading)
        XCTAssertEqual(items[2].state, .downloading)
        XCTAssertEqual(items[3].state, .queued)
        XCTAssertEqual(transport.startCalls.map(\.itemID), Array(items.prefix(3).map(\.id)))

        try await manager.pause(id: items[0].id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == items[0].id })?.state, .paused)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == items[3].id })?.state, .downloading)
        XCTAssertEqual(transport.startCalls.map(\.itemID), Array(items.map(\.id)))

        try await manager.resume(id: items[0].id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == items[0].id })?.state, .queued)
        await transport.complete(itemID: items[1].id, data: Data("two".utf8), fileName: "two.mkv")
        let rotated = await waitUntil {
            manager.downloads.first(where: { $0.id == items[0].id })?.state == .downloading
        }
        XCTAssertTrue(rotated)
        XCTAssertEqual(transport.startCalls.last?.itemID, items[0].id)
        XCTAssertEqual(manager.downloads.filter { $0.state == .downloading }.count, 3)
    }

    func testDuplicateTapDoesNotDuplicateOrDestroyFinishedDownload() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let engine = FakeTorrentEngine()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            engine: engine
        )
        let url = URL(string: "https://cdn.example.com/movie")!
        let first = try await manager.enqueueDirectDownload(
            url: url,
            titleID: "tmdb:25",
            displayName: "Movie"
        )
        let second = try await manager.enqueueDirectDownload(
            url: url,
            titleID: "tmdb:25",
            displayName: "Movie"
        )
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(transport.startCalls.count, 1)
        XCTAssertEqual(manager.downloads.count, 1)
        await transport.complete(itemID: first.id, data: Data("finished-video".utf8), fileName: "movie.mkv")
        let completed = await waitUntil { manager.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
        let saved = try XCTUnwrap(manager.downloads.first)
        let savedPath = saved.outputPath
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPath))

        let third = try await manager.enqueueDirectDownload(
            url: url,
            titleID: "tmdb:25",
            displayName: "Movie"
        )
        XCTAssertEqual(third.state, .completed)
        XCTAssertEqual(transport.startCalls.count, 1, "A finished Download must not restart")
        XCTAssertEqual(manager.downloads.count, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: savedPath)), Data("finished-video".utf8))

        let hash = String(repeating: "c", count: 40)
        let torrentFirst = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:26",
            displayName: "Torrent Movie"
        )
        let torrentSecond = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:26",
            displayName: "Torrent Movie"
        )
        XCTAssertEqual(torrentFirst.id, torrentSecond.id)
        let added = await engine.addedTorrents
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(manager.downloads.filter { $0.id == torrentFirst.id }.count, 1)
    }

    func testOldStuckDirectItemRecoversByFindingStreamOrFailsWithTryAgain() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let oldItem = DownloadItem(
            id: "tmdb:27:Old Movie",
            titleID: "tmdb:27",
            displayName: "Old Movie",
            outputPath: downloadsDirectory
                .appendingPathComponent("tmdb_27_Old-Movie")
                .appendingPathComponent("83b37c52de051f183229c06af3e09319")
                .path,
            totalBytes: 0,
            downloadedBytes: 0,
            state: .downloading,
            createdAt: Date(timeIntervalSinceReferenceDate: 0)
        )
        try await profileManager.upsertDownload(oldItem)

        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        await manager.refresh()
        let failed = await waitUntil {
            manager.downloads.first(where: { $0.id == oldItem.id })?.state == .failed
        }
        XCTAssertTrue(failed)
        XCTAssertTrue(
            manager.downloads.first(where: { $0.id == oldItem.id })?.errorMessage?
                .localizedCaseInsensitiveContains("Try again") == true
        )

        manager.streamResolver = { item, _ in
            DirectDownloadSource(
                itemID: item.id,
                url: URL(string: "https://cdn.example.com/found-old-movie.mkv")!,
                headers: [:],
                displayName: item.displayName
            )
        }
        try await manager.resume(id: oldItem.id)
        let recovered = await waitUntil {
            transport.startCalls.count == 1
                && manager.downloads.first(where: { $0.id == oldItem.id })?.state == .downloading
        }
        XCTAssertTrue(recovered)
        XCTAssertEqual(
            transport.startCalls.first?.request.url?.absoluteString,
            "https://cdn.example.com/found-old-movie.mkv"
        )
        await transport.complete(itemID: oldItem.id, data: Data("old-found".utf8), fileName: "Old.Movie.mkv")
        let completed = await waitUntil {
            manager.downloads.first(where: { $0.id == oldItem.id })?.state == .completed
        }
        XCTAssertTrue(completed)
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == oldItem.id }))
        XCTAssertTrue(final.outputPath.hasSuffix(".mkv"))
        XCTAssertEqual(manager.localPlaybackURL(titleID: "tmdb:27", episodeID: nil)?.path, final.outputPath)
    }

    func testTorrentBlockedByP2PRulesWaitsWithReasonAndNeverStarts() async throws {
        let profileManager = try await makeProfileManager()
        var settings = profileManager.settings
        settings.vpnOnlyP2P = true
        try await profileManager.updateSettings(settings)
        let box = MutableP2PBox(
            P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true, isVPNActive: false)
        )
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let engine = FakeTorrentEngine()
        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            engine: engine,
            keepAlive: keepAlive,
            p2pGuard: guardInstance
        )
        let hash = String(repeating: "d", count: 40)
        let item = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:28",
            displayName: "Waiting Movie"
        )
        XCTAssertEqual(item.state, .queued)
        XCTAssertNotNil(item.waitingReason)
        XCTAssertTrue(item.waitingReason?.localizedCaseInsensitiveContains("VPN") == true)
        let addedWhileBlocked = await engine.addedTorrents
        let startedWhileBlocked = await engine.startCount
        let healthWhileBlocked = await engine.healthCheckCalls
        XCTAssertTrue(addedWhileBlocked.isEmpty, "P2P-forbidden streams must not touch the engine")
        XCTAssertEqual(startedWhileBlocked, 0)
        XCTAssertEqual(healthWhileBlocked, 0)
        XCTAssertFalse(keepAlive.isActive)

        box.snapshot = P2PNetworkSnapshot(
            isConnected: true,
            isCellular: false,
            isWiFi: true,
            isVPNActive: true,
            activeVPNInterfaces: ["utun4"]
        )
        await manager.refresh()
        let started = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(started)
        XCTAssertNil(manager.downloads.first(where: { $0.id == item.id })?.waitingReason)
        let addedAfterAllowed = await engine.addedTorrents
        XCTAssertEqual(addedAfterAllowed.count, 1)
        XCTAssertTrue(keepAlive.isActive)

        box.snapshot = P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true, isVPNActive: false)
        await manager.refresh()
        let waiting = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(waiting.state, .queued)
        XCTAssertTrue(waiting.waitingReason?.localizedCaseInsensitiveContains("VPN") == true)
        XCTAssertFalse(keepAlive.isActive)
        let addedAfterBlockedAgain = await engine.addedTorrents
        XCTAssertEqual(addedAfterBlockedAgain.count, 1, "Blocked refresh must not start a new torrent")
        try await manager.delete(id: item.id)
    }

    func testTorrentContainerMoveResumesAndUpdatesPathsOnLaunch() async throws {
        let profileManager = try await makeProfileManager()
        let oldDownloads = try makeDirectory("downloads-old")
        let newDownloads = try makeDirectory("downloads-new")
        let oldEngine = FakeTorrentEngine()
        let oldFiles = [TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)]
        await oldEngine.configure(files: oldFiles)
        let oldTransport = FakeDirectDownloadTransport()
        let first = makeManager(
            profileManager: profileManager,
            downloadsDirectory: oldDownloads,
            transport: oldTransport,
            engine: oldEngine
        )
        let hash = String(repeating: "e", count: 40)
        let item = try await first.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:29",
            displayName: "Movie"
        )
        XCTAssertTrue(item.outputPath.hasPrefix(oldDownloads.path))
        let itemDirectoryName = URL(fileURLWithPath: item.outputPath).deletingLastPathComponent().lastPathComponent
        let oldItemDirectory = oldDownloads.appendingPathComponent(itemDirectoryName, isDirectory: true)
        let newItemDirectory = newDownloads.appendingPathComponent(itemDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: newDownloads, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: oldItemDirectory, to: newItemDirectory)
        try Data("partial-bytes".utf8).write(to: newItemDirectory.appendingPathComponent("Movie.mkv"))

        let newEngine = FakeTorrentEngine()
        await newEngine.configure(files: oldFiles)
        let restored = await newEngine.simulateRestoredTorrent(
            infoHash: hash,
            outputDirectory: newItemDirectory.path,
            files: oldFiles,
            progressBytes: 1_000
        )
        let second = makeManager(
            profileManager: profileManager,
            downloadsDirectory: newDownloads,
            transport: FakeDirectDownloadTransport(),
            engine: newEngine
        )
        await second.refresh()
        let resumed = await waitUntil {
            second.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(resumed)
        let resumedIDs = await newEngine.resumedTorrentIDs
        XCTAssertEqual(resumedIDs, [restored.id])
        let updated = try XCTUnwrap(second.downloads.first(where: { $0.id == item.id }))
        XCTAssertTrue(updated.outputPath.hasPrefix(newDownloads.path))
        XCTAssertTrue(updated.outputPath.hasSuffix("Movie.mkv"))
        try await second.delete(id: item.id)
    }

    func testDirectContainerMoveKeepsCompletedFilePlayable() async throws {
        let profileManager = try await makeProfileManager()
        let oldDownloads = try makeDirectory("downloads-old")
        let newDownloads = try makeDirectory("downloads-new")
        let transport = FakeDirectDownloadTransport()
        let first = makeManager(
            profileManager: profileManager,
            downloadsDirectory: oldDownloads,
            transport: transport
        )
        let item = try await first.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:30",
            displayName: "Movie"
        )
        await transport.complete(itemID: item.id, data: Data("offline".utf8), fileName: "Movie.mkv")
        let completed = await waitUntil { first.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
        let oldPath = try XCTUnwrap(first.downloads.first?.outputPath)
        let itemDirectory = URL(fileURLWithPath: oldPath).deletingLastPathComponent()
        try FileManager.default.removeItem(at: oldDownloads)
        try FileManager.default.createDirectory(at: newDownloads, withIntermediateDirectories: true)
        let newItemDirectory = newDownloads.appendingPathComponent(itemDirectory.lastPathComponent)
        try FileManager.default.createDirectory(at: newItemDirectory, withIntermediateDirectories: true)
        try Data("offline".utf8).write(to: newItemDirectory.appendingPathComponent("Movie.mkv"))

        let second = makeManager(
            profileManager: profileManager,
            downloadsDirectory: newDownloads,
            transport: FakeDirectDownloadTransport()
        )
        let url = try XCTUnwrap(second.localPlaybackURL(titleID: "tmdb:30", episodeID: nil))
        XCTAssertEqual(url.path, newItemDirectory.appendingPathComponent("Movie.mkv").path)
        XCTAssertEqual(try Data(contentsOf: url), Data("offline".utf8))
    }


    func testChoosingAnotherDirectStreamReplacesFailedSourceAndChecksPreflight() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        var available: Int64 = 1_000_000
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            availableDiskSpace: { available }
        )
        let oldStream = directStream("https://cdn.example.com/old-signed", headers: ["X-Old": "1"])
        let item = try await manager.enqueueDirectDownload(
            stream: oldStream,
            titleID: "tmdb:101",
            displayName: "Movie"
        )
        await transport.fail(itemID: item.id, reason: .wire(.webPage))
        let failed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(failed)

        let hls = directStream("https://cdn.example.com/live/index.m3u8")
        do {
            _ = try await manager.enqueueDirectDownload(stream: hls, titleID: "tmdb:101", displayName: "Movie")
            XCTFail("HLS replacement must be refused")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("HLS"))
        }
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .failed)
        XCTAssertEqual(transport.startCalls.count, 1)
        XCTAssertEqual(manager.directSources[item.id]?.url.absoluteString, "https://cdn.example.com/old-signed")

        available = 400
        let tooBig = directStream("https://cdn.example.com/huge", sizeBytes: 1_000)
        do {
            _ = try await manager.enqueueDirectDownload(stream: tooBig, titleID: "tmdb:101", displayName: "Movie")
            XCTFail("A replacement that needs more free space must be refused")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Not enough free space"))
        }
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .failed)
        XCTAssertEqual(transport.startCalls.count, 1)

        available = 1_000_000
        let newStream = directStream(
            "https://cdn.example.com/new-signed",
            title: "Movie.2024.720p.WEB-OTHER",
            provider: "addon.two",
            quality: "720p",
            headers: ["X-New": "1"]
        )
        let replaced = try await manager.enqueueDirectDownload(
            stream: newStream,
            titleID: "tmdb:101",
            displayName: "Movie"
        )
        XCTAssertEqual(replaced.state, .downloading)
        XCTAssertEqual(transport.startCalls.count, 2)
        let call = try XCTUnwrap(transport.startCalls.last)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/new-signed")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-New"), "1")
        XCTAssertNil(call.request.value(forHTTPHeaderField: "X-Old"))
        XCTAssertNil(call.resumeData)
        XCTAssertEqual(replaced.downloadedBytes, 0)
        XCTAssertEqual(manager.directSources[item.id]?.url.absoluteString, "https://cdn.example.com/new-signed")
    }

    func testChoosingSameDirectStreamWithNewLinkKeepsResumeDataAndBytes() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let resumeData = Data("same-stream-resume".utf8)
        transport.pauseHandler = { _, task in
            DirectDownloadPauseOutcome(
                resumeData: resumeData,
                downloadedBytes: task?.downloadedBytes ?? 500,
                totalBytes: task?.totalBytes ?? 1_000
            )
        }
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let stream = directStream("https://cdn.example.com/old-link")
        let item = try await manager.enqueueDirectDownload(
            stream: stream,
            titleID: "tmdb:102",
            displayName: "Movie"
        )
        await transport.emitProgress(itemID: item.id, downloadedBytes: 500, totalBytes: 1_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 500 }
        try await manager.pause(id: item.id)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertEqual(store.resumeData(for: item.id), resumeData)

        let renewed = directStream(
            "https://cdn.example.com/new-link",
            title: "Movie.2024.1080p.WEB-GRP",
            provider: "addon.one",
            quality: "1080p",
            headers: ["X-Renewed": "yes"]
        )
        let replaced = try await manager.enqueueDirectDownload(
            stream: renewed,
            titleID: "tmdb:102",
            displayName: "Movie"
        )
        XCTAssertEqual(replaced.state, .downloading)
        XCTAssertEqual(replaced.downloadedBytes, 500)
        XCTAssertEqual(replaced.totalBytes, 1_000)
        XCTAssertEqual(transport.startCalls.count, 2)
        let call = try XCTUnwrap(transport.startCalls.last)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/new-link")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-Renewed"), "yes")
        XCTAssertEqual(call.resumeData, resumeData)
        XCTAssertEqual(store.resumeData(for: item.id), resumeData)
        XCTAssertEqual(manager.directSources[item.id]?.url.absoluteString, "https://cdn.example.com/new-link")
    }

    func testChoosingDifferentDirectStreamDropsResumeDataBytesAndPartialFiles() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let resumeData = Data("old-resume".utf8)
        transport.pauseHandler = { _, task in
            DirectDownloadPauseOutcome(
                resumeData: resumeData,
                downloadedBytes: task?.downloadedBytes ?? 600,
                totalBytes: task?.totalBytes ?? 1_000
            )
        }
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            stream: directStream("https://cdn.example.com/old"),
            titleID: "tmdb:103",
            displayName: "Movie"
        )
        await transport.emitProgress(itemID: item.id, downloadedBytes: 600, totalBytes: 1_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 600 }
        try await manager.pause(id: item.id)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        let partial = manager.downloadDirectory(forID: item.id).appendingPathComponent("partial.mkv")
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: partial)
        XCTAssertEqual(store.resumeData(for: item.id), resumeData)

        let different = directStream(
            "https://cdn.example.com/other",
            title: "Movie.2024.720p.BluRay-OTHER",
            provider: "addon.two",
            quality: "720p",
            sizeBytes: 2_000
        )
        let replaced = try await manager.enqueueDirectDownload(
            stream: different,
            titleID: "tmdb:103",
            displayName: "Movie"
        )
        XCTAssertEqual(replaced.state, .downloading)
        XCTAssertEqual(replaced.downloadedBytes, 0)
        XCTAssertEqual(replaced.totalBytes, 2_000)
        XCTAssertNil(store.resumeData(for: item.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        let call = try XCTUnwrap(transport.startCalls.last)
        XCTAssertEqual(call.request.url?.absoluteString, "https://cdn.example.com/other")
        XCTAssertNil(call.resumeData)
        XCTAssertEqual(transport.startCalls.count, 2)
    }

    func testSwitchingBetweenTorrentAndDirectReplacesKindAndRemovesPartialFiles() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let engine = FakeTorrentEngine()
        let files = [TorrentFile(index: 0, name: "Movie.mkv", length: 2_000)]
        await engine.configure(files: files)
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            engine: engine
        )
        let hash = String(repeating: "a", count: 40)
        let torrentItem = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:104",
            displayName: "Movie"
        )
        let torrentPartial = manager.downloadDirectory(forID: torrentItem.id).appendingPathComponent("partial.bin")
        try Data("partial".utf8).write(to: torrentPartial)
        let added = await engine.addedTorrents
        let torrentID = try XCTUnwrap(added.first?.torrentID)

        let direct = directStream("https://cdn.example.com/direct-now")
        let switched = try await manager.enqueueDirectDownload(
            stream: direct,
            titleID: "tmdb:104",
            displayName: "Movie"
        )
        XCTAssertEqual(switched.state, .downloading)
        XCTAssertNil(switched.magnetURI)
        XCTAssertNil(switched.infoHash)
        XCTAssertFalse(FileManager.default.fileExists(atPath: torrentPartial.path))
        let removals = await engine.removals
        XCTAssertTrue(removals.contains { $0.torrentID == torrentID && $0.deleteFiles == true })
        XCTAssertEqual(transport.startCalls.count, 1)
        XCTAssertEqual(transport.startCalls.first?.request.url?.absoluteString, "https://cdn.example.com/direct-now")

        let directPartial = manager.downloadDirectory(forID: switched.id).appendingPathComponent("partial2.bin")
        try FileManager.default.createDirectory(at: directPartial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("partial2".utf8).write(to: directPartial)
        let hash2 = String(repeating: "b", count: 40)
        let switchedBack = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash2)",
            infoHash: hash2,
            titleID: "tmdb:104",
            displayName: "Movie"
        )
        XCTAssertEqual(switchedBack.state, .downloading)
        XCTAssertNotNil(switchedBack.magnetURI)
        XCTAssertTrue(transport.cancelledItemIDs.contains(switched.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directPartial.path))
        XCTAssertNil(manager.directSources[switched.id])
        let addedAfter = await engine.addedTorrents
        XCTAssertEqual(addedAfter.count, 2)
    }

    func testFinishedDownloadIsNotDestroyedByChoosingOtherKind() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let engine = FakeTorrentEngine()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            engine: engine
        )
        let item = try await manager.enqueueDirectDownload(
            stream: directStream("https://cdn.example.com/finished"),
            titleID: "tmdb:105",
            displayName: "Movie"
        )
        await transport.complete(itemID: item.id, data: Data("finished".utf8), fileName: "Movie.mkv")
        let completed = await waitUntil { manager.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
        let path = try XCTUnwrap(manager.downloads.first?.outputPath)
        let hash = String(repeating: "c", count: 40)
        let result = try await manager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:105",
            displayName: "Movie"
        )
        XCTAssertEqual(result.state, .completed)
        XCTAssertEqual(manager.downloads.first?.outputPath, path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        let added = await engine.addedTorrents
        XCTAssertTrue(added.isEmpty)
        XCTAssertEqual(transport.startCalls.count, 1)
    }


    func testCompletedAndCancelingTasksAreIgnoredOnRestore() async throws {
        for state in [DirectDownloadTaskState.completed, .canceling] {
            let profileManager = try await makeProfileManager()
            let downloadsDirectory = try makeDirectory("downloads-\(UUID().uuidString)")
            let transport = FakeDirectDownloadTransport()
            let first = makeManager(
                profileManager: profileManager,
                downloadsDirectory: downloadsDirectory,
                transport: transport
            )
            let item = try await first.enqueueDirectDownload(
                url: URL(string: "https://cdn.example.com/movie")!,
                titleID: "tmdb:110",
                displayName: "Movie"
            )
            XCTAssertEqual(transport.startCalls.count, 1)
            transport.simulateRunningTask(
                itemID: item.id,
                downloadedBytes: 100,
                totalBytes: 1_000,
                state: state
            )

            let second = makeManager(
                profileManager: profileManager,
                downloadsDirectory: downloadsDirectory,
                transport: transport
            )
            await second.refresh()
            XCTAssertEqual(
                transport.startCalls.count,
                2,
                "A \(state) task must not be adopted as running"
            )
            let restored = try XCTUnwrap(second.downloads.first(where: { $0.id == item.id }))
            XCTAssertEqual(restored.state, .downloading)
            XCTAssertEqual(restored.downloadedBytes, 0)
            try await second.delete(id: item.id)
        }
    }


    func testProgressAndFailureFromOlderTaskAreIgnored() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:111",
            displayName: "Movie"
        )
        await transport.emitProgress(itemID: item.id, downloadedBytes: 50, totalBytes: 1_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 50 }
        try await manager.pause(id: item.id)
        try await manager.resume(id: item.id)
        let taskIDs = transport.startCalls.map(\.taskID)
        XCTAssertEqual(taskIDs.count, 2)
        XCTAssertNotEqual(taskIDs[0], taskIDs[1])
        let oldTaskID = taskIDs[0]
        let currentTaskID = taskIDs[1]
        XCTAssertEqual(manager.downloads.first?.state, .downloading)

        await transport.emitProgress(
            itemID: item.id,
            taskID: oldTaskID,
            downloadedBytes: 999,
            totalBytes: 1_000
        )
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(manager.downloads.first?.downloadedBytes, 0)
        XCTAssertNil(manager.liveTransferStats[item.id])

        await transport.fail(
            itemID: item.id,
            taskID: oldTaskID,
            reason: .wire(.webPage)
        )
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(manager.downloads.first?.state, .downloading)
        XCTAssertNil(manager.downloads.first?.errorMessage)

        await transport.emitProgress(
            itemID: item.id,
            taskID: currentTaskID,
            downloadedBytes: 200,
            totalBytes: 1_000
        )
        let progressed = await waitUntil {
            manager.downloads.first?.downloadedBytes == 200
        }
        XCTAssertTrue(progressed)
        await transport.fail(
            itemID: item.id,
            taskID: currentTaskID,
            reason: .wire(.webPage)
        )
        let failed = await waitUntil { manager.downloads.first?.state == .failed }
        XCTAssertTrue(failed)
        XCTAssertTrue(
            manager.downloads.first?.errorMessage?.localizedCaseInsensitiveContains("web page") == true
        )
    }

    func testOlderTaskFinishingWithValidFileWinsAndCancelsNewerTask() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:112",
            displayName: "Movie"
        )
        try await manager.pause(id: item.id)
        try await manager.resume(id: item.id)
        let taskIDs = transport.startCalls.map(\.taskID)
        XCTAssertEqual(taskIDs.count, 2)
        let oldTaskID = taskIDs[0]
        let currentTaskID = taskIDs[1]
        XCTAssertNotEqual(oldTaskID, currentTaskID)
        XCTAssertEqual(transport.currentActiveTasks.first?.taskID, currentTaskID)

        await transport.complete(
            itemID: item.id,
            taskID: oldTaskID,
            data: Data("old-valid-file".utf8),
            fileName: "Old.Valid.mkv"
        )
        let completed = await waitUntil { manager.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
        let final = try XCTUnwrap(manager.downloads.first)
        XCTAssertTrue(final.outputPath.hasSuffix("Old.Valid.mkv"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), Data("old-valid-file".utf8))
        XCTAssertTrue(transport.cancelledItemIDs.contains(item.id), "The newer task must be cancelled")
        XCTAssertTrue(transport.currentActiveTasks.isEmpty)
        XCTAssertEqual(transport.startCalls.count, 2)
    }


    func testTransientCancellationWritesResumeDataAndRetriesAutomatically() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:120",
            displayName: "Movie"
        )
        await transport.emitProgress(itemID: item.id, downloadedBytes: 300, totalBytes: 1_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 300 }
        let resume = Data("system-cancel-resume-data".utf8)
        await transport.fail(
            itemID: item.id,
            reason: .network("The Download was interrupted. Try again."),
            wasResume: false,
            resumeData: resume,
            isTransient: true
        )
        let retried = await waitUntil { transport.startCalls.count == 2 }
        XCTAssertTrue(retried)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertEqual(store.resumeData(for: item.id), resume)
        let call = try XCTUnwrap(transport.startCalls.last)
        XCTAssertEqual(call.resumeData, resume)
        XCTAssertEqual(manager.downloads.first?.state, .downloading)
        XCTAssertNil(manager.downloads.first?.errorMessage)
        await transport.emitProgress(itemID: item.id, downloadedBytes: 600, totalBytes: 1_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 600 }
        XCTAssertEqual(manager.directRetryAttempts[item.id], 0)
        await transport.complete(itemID: item.id, data: Data("done".utf8), fileName: "Movie.mkv")
        let completed = await waitUntil { manager.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
        XCTAssertNil(store.resumeData(for: item.id))
    }

    func testTransientFailuresRetryFiveTimesThenFailAndTryAgainContinuesFromResumeData() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            retryBaseDelay: 0.005
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:121",
            displayName: "Movie"
        )
        await transport.emitProgress(itemID: item.id, downloadedBytes: 100, totalBytes: 1_000)
        _ = await waitUntil { manager.downloads.first?.downloadedBytes == 100 }
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        var lastResume = Data()
        for attempt in 1...6 {
            let currentTaskID = try XCTUnwrap(transport.startCalls.last?.taskID)
            lastResume = Data("resume-\(attempt)".utf8)
            await transport.fail(
                itemID: item.id,
                taskID: currentTaskID,
                reason: .network("The network connection was lost. Try again."),
                wasResume: attempt > 1,
                resumeData: lastResume,
                isTransient: true
            )
            if attempt < 6 {
                let nextStarted = await waitUntil { transport.startCalls.count == attempt + 1 }
                XCTAssertTrue(nextStarted, "Transient failure \(attempt) should retry")
                XCTAssertEqual(transport.startCalls.last?.resumeData, lastResume)
                XCTAssertEqual(manager.downloads.first?.state, .downloading)
                XCTAssertNil(manager.downloads.first?.errorMessage)
            }
        }
        let failed = await waitUntil { manager.downloads.first?.state == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(transport.startCalls.count, 6)
        XCTAssertTrue(
            manager.downloads.first?.errorMessage?.localizedCaseInsensitiveContains("network connection was lost") == true
        )
        XCTAssertEqual(store.resumeData(for: item.id), lastResume)

        try await manager.resume(id: item.id)
        let retried = await waitUntil { transport.startCalls.count == 7 }
        XCTAssertTrue(retried)
        XCTAssertEqual(transport.startCalls.last?.resumeData, lastResume)
        let currentTaskID = try XCTUnwrap(transport.startCalls.last?.taskID)
        await transport.complete(
            itemID: item.id,
            taskID: currentTaskID,
            data: Data("finished".utf8),
            fileName: "Movie.mkv"
        )
        let completed = await waitUntil { manager.downloads.first?.state == .completed }
        XCTAssertTrue(completed)
    }

    func testRestoreWaitsForArrivingResumeEventBeforeStartingFromZero() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let firstTransport = FakeDirectDownloadTransport()
        let first = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: firstTransport
        )
        let item = try await first.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:122",
            displayName: "Movie"
        )
        let resume = Data("arrived-during-restore".utf8)

        let secondTransport = FakeDirectDownloadTransport()
        secondTransport.activeTasksHook = {
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000)
                await secondTransport.fail(
                    itemID: item.id,
                    taskID: 900,
                    reason: .network("The network connection was lost. Try again."),
                    wasResume: false,
                    resumeData: resume,
                    isTransient: true
                )
            }
        }
        let second = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: secondTransport,
            retryBaseDelay: 0.05,
            restoreDrainDelay: 0.05
        )
        await second.refresh()
        XCTAssertEqual(
            secondTransport.startCalls.count,
            0,
            "Restore must wait for the arriving event instead of starting from zero"
        )
        let retried = await waitUntil(timeout: 2) { secondTransport.startCalls.count == 1 }
        XCTAssertTrue(retried)
        XCTAssertEqual(secondTransport.startCalls.first?.resumeData, resume)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertEqual(store.resumeData(for: item.id), resume)
        XCTAssertEqual(second.downloads.first?.state, .downloading)
    }


    func testUnreadableSourcesFileIsNotOverwrittenByInitRestoreFinishOrFail() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads-unreadable")
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let corrupt = Data("corrupt-sources-file".utf8)
        try corrupt.write(to: store.sourcesFileURL)
        let item = DownloadItem(
            id: "tmdb:130:Movie",
            titleID: "tmdb:130",
            displayName: "Movie",
            outputPath: store.downloadsDirectory
                .appendingPathComponent("tmdb_130_Movie")
                .appendingPathComponent("Movie.mkv")
                .path,
            state: .downloading
        )
        try await profileManager.upsertDownload(item)

        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        XCTAssertTrue(manager.directSourcesUnreadable)
        XCTAssertEqual(try Data(contentsOf: store.sourcesFileURL), corrupt)

        await manager.refresh()
        let failed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(try Data(contentsOf: store.sourcesFileURL), corrupt)

        await manager.failDirectItem(
            id: item.id,
            message: "expired",
            removeSource: true
        )
        XCTAssertEqual(try Data(contentsOf: store.sourcesFileURL), corrupt)

        let finishedFile = try makeDirectory("finished-output").appendingPathComponent("Movie.mkv")
        try Data("video".utf8).write(to: finishedFile)
        await manager.handleDirectEvent(.finished(
            itemID: item.id,
            taskID: 1,
            fileURL: finishedFile,
            totalBytes: 5
        ))
        let completed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed)
        XCTAssertEqual(try Data(contentsOf: store.sourcesFileURL), corrupt)
        XCTAssertEqual(store.loadSources(), .unreadable)
    }


    func testFallbackDestinationUsesTheItemDownloadDirectory() throws {
        let downloadsDirectory = try makeDirectory("downloads-fallback")
        let itemID = "tmdb:141:Old Movie: Extra"
        let destination = DownloadManager.fallbackDestination(
            itemID: itemID,
            downloadsDirectory: downloadsDirectory
        )
        XCTAssertEqual(
            destination.directory,
            downloadsDirectory.appendingPathComponent(
                DownloadManager.sanitizedName(itemID),
                isDirectory: true
            )
        )
        XCTAssertEqual(destination.displayName, "Old Movie: Extra")
        XCTAssertEqual(destination.itemID, itemID)
    }


    func testPauseDuringCompletionLeavesCompletedDownloadAlone() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:150",
            displayName: "Movie"
        )
        let taskID = try XCTUnwrap(transport.startCalls.first?.taskID)
        let payload = Data("completed-during-pause".utf8)
        transport.pauseAsyncHandler = { itemID, _ in
            await transport.complete(
                itemID: itemID,
                taskID: taskID,
                data: payload,
                fileName: "Movie.mkv"
            )
            return DirectDownloadPauseOutcome(
                resumeData: Data("stale-resume".utf8),
                downloadedBytes: 1,
                totalBytes: 10
            )
        }
        try await manager.pause(id: item.id)
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(final.state, .completed)
        XCTAssertEqual(final.downloadedBytes, Int64(payload.count))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), payload)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertNil(store.resumeData(for: item.id))
    }

    func testPauseDuringDeleteDoesNotWriteRowOrResumeData() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/movie")!,
            titleID: "tmdb:151",
            displayName: "Movie"
        )
        transport.pauseAsyncHandler = { itemID, _ in
            try? await manager.delete(id: itemID)
            return DirectDownloadPauseOutcome(
                resumeData: Data("stale-resume".utf8),
                downloadedBytes: 5,
                totalBytes: 10
            )
        }
        try await manager.pause(id: item.id)
        XCTAssertTrue(manager.downloads.isEmpty)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertNil(store.resumeData(for: item.id))
    }

    func testRestoreSkipsItemDeletedDuringEventWaitAndStartsRemainingOne() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let itemA = DownloadItem(
            id: "tmdb:152:A",
            titleID: "tmdb:152",
            displayName: "A",
            outputPath: downloadsDirectory.appendingPathComponent("a.mp4").path,
            state: .downloading
        )
        let itemB = DownloadItem(
            id: "tmdb:153:B",
            titleID: "tmdb:153",
            displayName: "B",
            outputPath: downloadsDirectory.appendingPathComponent("b.mp4").path,
            state: .downloading
        )
        try await profileManager.upsertDownload(itemA)
        try await profileManager.upsertDownload(itemB)
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport,
            restoreDrainDelay: 0.05
        )
        manager.streamResolver = { item, _ in
            DirectDownloadSource(
                itemID: item.id,
                url: URL(string: "https://cdn.example.com/\(item.displayName)")!,
                headers: [:],
                displayName: item.displayName
            )
        }
        let itemAID = itemA.id
        transport.activeTasksHook = {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000)
                try? await manager.delete(id: itemAID)
            }
        }
        await manager.refresh()
        XCTAssertEqual(manager.downloads.map(\.id), [itemB.id])
        XCTAssertEqual(manager.downloads.first?.state, .downloading)
        XCTAssertEqual(transport.startCalls.map(\.itemID), [itemB.id])
    }


    func testExpiredLinkSearchDoesNotBlockProgressOfOtherDownloads() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let itemA = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/a")!,
            titleID: "tmdb:160",
            displayName: "A"
        )
        let itemB = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/b")!,
            titleID: "tmdb:161",
            displayName: "B"
        )
        var resolverStarted = false
        var releaseResolver: CheckedContinuation<DirectDownloadSource?, Never>?
        manager.streamResolver = { item, _ in
            resolverStarted = true
            return await withCheckedContinuation { continuation in
                releaseResolver = continuation
            }
        }
        await transport.fail(itemID: itemA.id, reason: .wire(.expiredLink(403)))
        let started = await waitUntil { resolverStarted }
        XCTAssertTrue(started)

        await transport.emitProgress(itemID: itemB.id, downloadedBytes: 250, totalBytes: 1_000)
        let progressed = await waitUntil { manager.downloads.first(where: { $0.id == itemB.id })?.downloadedBytes == 250 }
        XCTAssertTrue(progressed, "Other Downloads must keep making progress during a Stream search")
        XCTAssertEqual(transport.startCalls.filter { $0.itemID == itemA.id }.count, 1)

        let replacement = DirectDownloadSource(
            itemID: itemA.id,
            url: URL(string: "https://cdn.example.com/a-new")!,
            headers: [:],
            displayName: "A"
        )
        releaseResolver?.resume(returning: replacement)
        releaseResolver = nil
        let restarted = await waitUntil { transport.startCalls.filter { $0.itemID == itemA.id }.count == 2 }
        XCTAssertTrue(restarted)
        XCTAssertEqual(
            transport.startCalls.last(where: { $0.itemID == itemA.id })?.request.url?.absoluteString,
            "https://cdn.example.com/a-new"
        )
    }

    func testExpiredLinkSearchDoesNotStartIfPausedMeanwhile() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let transport = FakeDirectDownloadTransport()
        let manager = makeManager(
            profileManager: profileManager,
            downloadsDirectory: downloadsDirectory,
            transport: transport
        )
        let item = try await manager.enqueueDirectDownload(
            url: URL(string: "https://cdn.example.com/a")!,
            titleID: "tmdb:162",
            displayName: "A"
        )
        var resolverStarted = false
        var releaseResolver: CheckedContinuation<DirectDownloadSource?, Never>?
        manager.streamResolver = { item, _ in
            resolverStarted = true
            return await withCheckedContinuation { continuation in
                releaseResolver = continuation
            }
        }
        await transport.fail(itemID: item.id, reason: .wire(.expiredLink(403)))
        let started = await waitUntil { resolverStarted }
        XCTAssertTrue(started)
        try await manager.pause(id: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .paused)

        let replacement = DirectDownloadSource(
            itemID: item.id,
            url: URL(string: "https://cdn.example.com/a-new")!,
            headers: [:],
            displayName: "A"
        )
        releaseResolver?.resume(returning: replacement)
        releaseResolver = nil
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(transport.startCalls.filter { $0.itemID == item.id }.count, 1)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .paused)
    }

    func testProgressAndPersistIntervalsDefaultToTwiceASecondAndEveryFewSeconds() async throws {
        let profileManager = try await makeProfileManager()
        let downloadsDirectory = try makeDirectory("downloads")
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            directTransport: FakeDirectDownloadTransport(),
            downloadsDirectory: downloadsDirectory
        )
        XCTAssertEqual(manager.directProgressInterval, 0.5)
        XCTAssertEqual(manager.directPersistInterval, 3.0)
        XCTAssertEqual(manager.maxConcurrentDownloads, 3)
    }
}

private final class MutableP2PBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: P2PNetworkSnapshot

    init(_ snapshot: P2PNetworkSnapshot) {
        self.value = snapshot
    }

    var snapshot: P2PNetworkSnapshot {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
