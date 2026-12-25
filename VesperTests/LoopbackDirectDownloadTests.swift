import Network
import XCTest
@testable import Vesper

@MainActor
final class LoopbackDirectDownloadTests: XCTestCase {
    private var temporaryDirectories: [URL] = []
    private var transports: [BackgroundDirectDownloadTransport] = []
    private var servers: [StreamingTestServer] = []

    override func tearDown() async throws {
        for transport in transports {
            transport.invalidate()
        }
        transports.removeAll()
        for server in servers {
            server.stop()
        }
        servers.removeAll()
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

    private func makeServer(
        handler: @escaping @Sendable (StreamingTestServer.Request) -> StreamingTestServer.Route?
    ) throws -> StreamingTestServer {
        let server = try StreamingTestServer(handler: handler)
        servers.append(server)
        return server
    }

    private func makeTransport() -> BackgroundDirectDownloadTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        let transport = BackgroundDirectDownloadTransport(configuration: configuration)
        transports.append(transport)
        return transport
    }

    private func makeManager(
        transport: BackgroundDirectDownloadTransport,
        downloadsDirectory: URL,
        profileManager: ProfileManager? = nil
    ) async throws -> (ProfileManager, DownloadManager) {
        let managerProfile: ProfileManager
        if let profileManager {
            managerProfile = profileManager
        } else {
            let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
            managerProfile = try await TorrentTestSupport.makeProfileManager(
                baseDirectory: storeDirectory
            )
        }
        let manager = DownloadManager(
            profileManager: managerProfile,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            directTransport: transport,
            downloadsDirectory: downloadsDirectory,
            pollInterval: 1.0,
            directProgressInterval: 0.02,
            directPersistInterval: 0.1
        )
        return (managerProfile, manager)
    }

    private func waitUntil(
        timeout: TimeInterval = 6,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func patternBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        for index in 0..<count {
            data[index] = UInt8((index * 31 + 7) & 0xff)
        }
        return data
    }

    // MARK: - Tests

    func testBackgroundConfigurationIsFixedNonDiscretionaryAndLaunchesEvents() {
        let configuration = BackgroundDirectDownloadTransport.makeBackgroundConfiguration()
        XCTAssertFalse(configuration.isDiscretionary)
        XCTAssertTrue(configuration.sessionSendsLaunchEvents)
        XCTAssertEqual(
            BackgroundDirectDownloadTransport.sessionIdentifier,
            "app.vesper.ipad.direct-downloads"
        )
    }


    func testTransportCreatesSessionOnFirstActiveTasksPauseAndCancel() async {
        let active = makeTransport()
        XCTAssertFalse(active.hasCreatedSession)
        _ = await active.activeTasks()
        XCTAssertTrue(active.hasCreatedSession)

        let pausing = makeTransport()
        XCTAssertFalse(pausing.hasCreatedSession)
        let outcome = await pausing.pause(itemID: "missing")
        XCTAssertNil(outcome.resumeData)
        XCTAssertTrue(pausing.hasCreatedSession)

        let cancelling = makeTransport()
        XCTAssertFalse(cancelling.hasCreatedSession)
        await cancelling.cancel(itemID: "missing")
        XCTAssertTrue(cancelling.hasCreatedSession)
    }


    func testFinishedFileIsSavedWhenDestinationWasMissing() async throws {
        let body = patternBytes(32_768)
        let server = try makeServer { _ in
            StreamingTestServer.Route(
                headers: ["Content-Type": "video/x-matroska"],
                body: body,
                chunkSize: 4_096,
                chunkDelay: 0.03
            )
        }
        let transport = makeTransport()
        let downloadsDirectory = try makeDirectory("downloads-missing-destination")
        let (_, manager) = try await makeManager(
            transport: transport,
            downloadsDirectory: downloadsDirectory
        )
        let item = try await manager.enqueueDirectDownload(
            url: server.baseURL.appendingPathComponent("download/no-extension"),
            titleID: "tmdb:140",
            displayName: "Restored Movie"
        )
        transport.unregisterDestination(itemID: item.id)
        let completed = await waitUntil(timeout: 6) {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed, "A finished file must never be lost for lack of a destination")
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        let expectedDirectory = manager.downloadDirectory(forID: item.id).path
        XCTAssertTrue(final.outputPath.hasPrefix(expectedDirectory))
        XCTAssertTrue(final.outputPath.hasSuffix(".mkv"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), body)
    }


    func testPendingEventsKeepNewestProgressAndNeverDropFinished() async throws {
        let body = patternBytes(100_000)
        let server = try makeServer { _ in
            StreamingTestServer.Route(
                headers: ["Content-Type": "video/x-matroska"],
                body: body,
                chunkSize: 128,
                chunkDelay: 0.0005
            )
        }
        let transport = makeTransport()
        let directory = try makeDirectory("pending-events-destination")
        let itemID = "tmdb:170:Movie"
        let url = server.baseURL.appendingPathComponent("download/pending")
        transport.registerDestination(
            DirectDownloadDestination(
                itemID: itemID,
                directory: directory,
                displayName: "Movie",
                originalURL: url
            )
        )
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        _ = try await transport.start(itemID: itemID, request: request, resumeData: nil)

        let deadline = Date().addingTimeInterval(10)
        var finishedFile: URL?
        while Date() < deadline {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )) ?? []
            if let file = files.first(where: { $0.pathExtension == "mkv" }) {
                finishedFile = file
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let file = try XCTUnwrap(finishedFile, "The background transfer should finish without a handler")

        let recorder = EventRecorder()
        let completion = CompletionBox()
        transport.handleBackgroundEvents {
            completion.markCalled()
        }
        transport.urlSessionDidFinishEvents(forBackgroundURLSession: URLSession.shared)
        transport.eventHandler = { event in
            recorder.record(event)
        }
        let completed = await waitUntil(timeout: 3) {
            completion.isCalled && recorder.events.count >= 2
        }
        XCTAssertTrue(completed, "Background completion must wait for delivered events and then fire")
        let events = recorder.events
        let progress = events.compactMap { event -> Int64? in
            if case .progress(_, _, let downloadedBytes, _, _) = event { return downloadedBytes }
            return nil
        }
        let finished = events.filter {
            if case .finished = $0 { return true }
            return false
        }
        XCTAssertEqual(progress.count, 1, "Only the newest progress event per item is kept")
        XCTAssertEqual(finished.count, 1, "A finished event is never dropped")
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(try Data(contentsOf: file), body)
    }

    func testRealProgressStreamsToCompletionWithMissingExtension() async throws {
        let body = patternBytes(120_000)
        let server = try makeServer { _ in
            StreamingTestServer.Route(
                headers: ["Content-Type": "video/x-matroska"],
                body: body,
                chunkSize: 8_000,
                chunkDelay: 0.025
            )
        }
        let transport = makeTransport()
        let downloadsDirectory = try makeDirectory("downloads-real-progress")
        let (profileManager, manager) = try await makeManager(
            transport: transport,
            downloadsDirectory: downloadsDirectory
        )
        let item = try await manager.enqueueDirectDownload(
            url: server.baseURL.appendingPathComponent("download/83b37c52de051f183229c06af3e09319"),
            titleID: "tmdb:100",
            displayName: "Real Progress Movie"
        )
        var sawPartialProgress = false
        let completed = await waitUntil(timeout: 8) {
            if let current = manager.downloads.first(where: { $0.id == item.id }) {
                if current.state == .downloading, current.downloadedBytes > 0, current.downloadedBytes < Int64(body.count) {
                    sawPartialProgress = true
                }
                return current.state == .completed
            }
            return false
        }
        XCTAssertTrue(completed)
        XCTAssertTrue(sawPartialProgress, "Progress must update while bytes are arriving")
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertTrue(final.outputPath.hasSuffix(".mkv"), "Missing extension falls back to mkv")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), body)
        XCTAssertEqual(final.totalBytes, Int64(body.count))
        XCTAssertEqual(final.downloadedBytes, Int64(body.count))
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(server.requests.first?.path, "/download/83b37c52de051f183229c06af3e09319")
        XCTAssertTrue(profileManager.downloads.first(where: { $0.id == item.id })?.state == .completed)
        XCTAssertNil(manager.liveTransferStats[item.id])
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertNil(store.resumeData(for: item.id))
        XCTAssertEqual(store.loadSources(), .missing, "Completed downloads forget their signed URL")
    }

    func testRealPauseAndResumeContinuesWithByteRange() async throws {
        let body = patternBytes(240_000)
        let server = try makeServer { _ in
            StreamingTestServer.Route(
                headers: ["Content-Type": "video/x-matroska"],
                body: body,
                chunkSize: 12_000,
                chunkDelay: 0.04,
                supportRanges: true
            )
        }
        let transport = makeTransport()
        let downloadsDirectory = try makeDirectory("downloads-real-pause")
        let (_, manager) = try await makeManager(
            transport: transport,
            downloadsDirectory: downloadsDirectory
        )
        let item = try await manager.enqueueDirectDownload(
            url: server.baseURL.appendingPathComponent("movie.mkv"),
            titleID: "tmdb:101",
            displayName: "Resume Movie"
        )
        let reachedPartial = await waitUntil(timeout: 5) {
            guard let current = manager.downloads.first(where: { $0.id == item.id }) else { return false }
            return current.state == .downloading && current.downloadedBytes >= 24_000
        }
        XCTAssertTrue(reachedPartial, "Should reach partial progress before pausing")
        let beforePause = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertGreaterThan(beforePause.downloadedBytes, 0)
        XCTAssertLessThan(beforePause.downloadedBytes, Int64(body.count))

        try await manager.pause(id: item.id)
        let paused = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(paused.state, .paused)
        XCTAssertGreaterThan(paused.downloadedBytes, 0)
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertNotNil(store.resumeData(for: item.id), "Pause must keep resume data on disk")
        let backup = String(decoding: try await manager.profileManager.exportBackup(), as: UTF8.self)
        XCTAssertFalse(backup.contains(".resume"))
        XCTAssertFalse(backup.contains("127.0.0.1"))

        try await manager.resume(id: item.id)
        let completed = await waitUntil(timeout: 8) {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed, "Resumed download must complete")
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertEqual(final.errorMessage, nil)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), body)
        let rangeRequests = server.requests.filter { $0.range?.hasPrefix("bytes=") == true }
        XCTAssertFalse(rangeRequests.isEmpty, "Resume must ask the server for the remaining byte range")
        XCTAssertTrue(server.requests.count >= 2)
        XCTAssertNil(store.resumeData(for: item.id))
    }

    func testRealResumeStartsOverWhenServerIgnoresRange() async throws {
        let body = patternBytes(200_000)
        let server = try makeServer { _ in
            StreamingTestServer.Route(
                headers: ["Content-Type": "video/mp4"],
                body: body,
                chunkSize: 12_000,
                chunkDelay: 0.03,
                supportRanges: false
            )
        }
        let transport = makeTransport()
        let downloadsDirectory = try makeDirectory("downloads-real-norange")
        let (_, manager) = try await makeManager(
            transport: transport,
            downloadsDirectory: downloadsDirectory
        )
        let item = try await manager.enqueueDirectDownload(
            url: server.baseURL.appendingPathComponent("movie.mp4"),
            titleID: "tmdb:102",
            displayName: "No Range Movie"
        )
        let reachedPartial = await waitUntil(timeout: 5) {
            guard let current = manager.downloads.first(where: { $0.id == item.id }) else { return false }
            return current.state == .downloading && current.downloadedBytes >= 20_000
        }
        XCTAssertTrue(reachedPartial)
        try await manager.pause(id: item.id)
        XCTAssertEqual(manager.downloads.first(where: { $0.id == item.id })?.state, .paused)
        try await manager.resume(id: item.id)
        let completed = await waitUntil(timeout: 10) {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed, "A server without range support must still finish by starting over")
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertNil(final.errorMessage)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), body)
        XCTAssertGreaterThanOrEqual(server.requests.count, 2)
    }

    func testRealTransportRejectsHTMLJSONAndHLSPLAINLY() async throws {
        let html = Data("<!DOCTYPE html><html><body>Blocked</body></html>".utf8)
        let json = Data("{\"error\":\"forbidden\"}".utf8)
        let hls = Data("#EXTM3U\n#EXT-X-VERSION:3\n".utf8)
        let server = try makeServer { request in
            switch request.path {
            case "/page":
                return StreamingTestServer.Route(
                    headers: ["Content-Type": "text/html"],
                    body: html,
                    chunkSize: 1024,
                    chunkDelay: 0
                )
            case "/json":
                return StreamingTestServer.Route(
                    headers: ["Content-Type": "application/json"],
                    body: json,
                    chunkSize: 1024,
                    chunkDelay: 0
                )
            case "/live":
                return StreamingTestServer.Route(
                    headers: ["Content-Type": "application/vnd.apple.mpegurl"],
                    body: hls,
                    chunkSize: 1024,
                    chunkDelay: 0
                )
            case "/mislabeled":
                return StreamingTestServer.Route(
                    headers: ["Content-Type": "video/mp4"],
                    body: html,
                    chunkSize: 1024,
                    chunkDelay: 0
                )
            default:
                return nil
            }
        }
        let transport = makeTransport()
        let downloadsDirectory = try makeDirectory("downloads-real-reject")
        let (_, manager) = try await makeManager(
            transport: transport,
            downloadsDirectory: downloadsDirectory
        )

        func expectFailure(path: String, contains: String, titleID: String) async throws {
            let item = try await manager.enqueueDirectDownload(
                url: server.baseURL.appendingPathComponent(path),
                titleID: titleID,
                displayName: "Rejected \(path)"
            )
            let failed = await waitUntil {
                manager.downloads.first(where: { $0.id == item.id })?.state == .failed
            }
            XCTAssertTrue(failed, "\(path) should fail")
            let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
            XCTAssertTrue(
                final.errorMessage?.localizedCaseInsensitiveContains(contains) == true,
                "\(path) error was: \(final.errorMessage ?? "nil")"
            )
            let directory = downloadsDirectory.appendingPathComponent("tmdb_\(titleID)_Rejected-_\(path.dropFirst())")
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            XCTAssertFalse(files.contains { $0.hasSuffix(".mkv") || $0.hasSuffix(".mp4") })
        }

        try await expectFailure(path: "/page", contains: "web page", titleID: "103")
        try await expectFailure(path: "/json", contains: "data instead of a video", titleID: "104")
        try await expectFailure(path: "/live", contains: "HLS", titleID: "105")
        try await expectFailure(path: "/mislabeled", contains: "web page", titleID: "107")
    }

    func testRealContentDispositionNamesTheSavedFile() async throws {
        let body = patternBytes(20_000)
        let server = try makeServer { _ in
            StreamingTestServer.Route(
                headers: [
                    "Content-Type": "video/mp4",
                    "Content-Disposition": "attachment; filename=\"Film.Name.720p.mp4\""
                ],
                body: body
            )
        }
        let transport = makeTransport()
        let downloadsDirectory = try makeDirectory("downloads-real-cd")
        let (_, manager) = try await makeManager(
            transport: transport,
            downloadsDirectory: downloadsDirectory
        )
        let item = try await manager.enqueueDirectDownload(
            url: server.baseURL.appendingPathComponent("download/xyz"),
            titleID: "tmdb:106",
            displayName: "Film"
        )
        let completed = await waitUntil {
            manager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed)
        let final = try XCTUnwrap(manager.downloads.first(where: { $0.id == item.id }))
        XCTAssertTrue(final.outputPath.hasSuffix("Film.Name.720p.mp4"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)), body)
    }
}


private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DirectDownloadEvent] = []

    var events: [DirectDownloadEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ event: DirectDownloadEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }
}

private final class CompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false

    var isCalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return called
    }

    func markCalled() {
        lock.lock()
        called = true
        lock.unlock()
    }
}
