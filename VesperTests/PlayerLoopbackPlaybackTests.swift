import Foundation
import Network
import XCTest
@testable import Vesper

/// Tiny valid VP8/WebM fixture (2 s, 64x64, video only) used to exercise
/// the real FFmpeg open path against a stalling loopback server.
private enum TinyVideoFixture {
    static let data: Data = Data(base64Encoded: base64)!
    private static let base64 = """
    GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAAPEEU2bdLpNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIHWTbuMU6uEElTDZ1OsggEyTbuMU6uEHFO7a1OsggOu7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmsCrXsYMPQkBNgIxMYXZmNjMuMS4xMDJXQYxMYXZmNjMuMS4xMDJEiYhAn0AAAAAAABZUrmvXrgEAAAAAAABO14EBc8WIV59O+I34bE+cgQAitZyDdW5kiIEAhoVWX1ZQOIOBASPjg4QF9eEA4JCwgUC6gUCagQJVsIRVuYEBVe6BAOwBAAAAAAAAAgAAElTDZ/pzc59jwIBnyJlFo4dFTkNPREVSRIeMTGF2ZjYzLjEuMTAyc3PVY8CLY8WIV59O+I34bE9nyKBFo4dFTkNPREVSRIeTTGF2YzYzLjEuMTAyIGxpYnZweGfIoUWjiERVUkFUSU9ORIeTMDA6MDA6MDIuMDAwMDAwMDAwAB9DtnVB9+eBAKOqgQAAgPACAJ0BKkAAQAAARwiFhYiFhIgCAgAGcDxCYAqyIPcwAP7/q1CAo5aBAGQA0QEAARAQABgAGFgv9AAIjoAAo5aBAMgA0QEAARAQABgAGFgv9AAIjoAAo5aBASwA0QEAARAQABgAGFgv9AAIjoAAo5aBAZAA0QEAARAQABgAGFgv9AAIjoAAo5aBAfQA0QEAARAQABgAGFgv9AAIjoAAo5aBAlgA0QEAARAQABgAGFgv9AAIjoAAo5aBArwA0QEAARAQFGAAYWC/0AAiOgAAo5aBAyAA0QEAARAQABgAGFgv9AAIjoAAo5aBA4QA0QEAARAQABgAGFgv9AAIjoAAo5aBA+gA0QEAARAQABgAGFgv9AAIjoAAo5aBBEwA0QEAARAQABgAGFgv9AAIjoAAo5aBBLAA0QEAARAQABgAGFgv9AAIjoAAo5aBBRQA0QEAARAQABgAGFgv9AAIjoAAo5aBBXgA0QEAARAQABgAGFgv9AAIjoAAo5aBBdwA0QEAARAQABgAGFgv9AAIjoAAo5aBBkAA0QEAARAQABgAGFgv9AAIjoAAo5aBBqQA0QEAARAQABgAGFgv9AAIjoAAo5aBBwgA0QEAARAQFGAAYWC/0AAiOgAAo5aBB2wA0QEAARAQABgAGFgv9AAIjoAAHFO7a5G7j7OBALeK94EB8YIBsfCBAw==
    """
}

/// Loopback HTTP server that sends response headers immediately, then stalls
/// for a configurable duration before sending the body.
private final class StallingHTTPServer: @unchecked Sendable {
    private let body: Data
    private let stallSeconds: TimeInterval
    private let queue = DispatchQueue(label: "VesperTests.StallingHTTPServer")
    private let lock = NSLock()
    private var stopped = false
    private var sendTasks: [Task<Void, Never>] = []
    private var server: LoopbackHTTPServer!

    let requestArrived = DispatchSemaphore(value: 0)
    let headersSent = DispatchSemaphore(value: 0)
    let clientClosed = DispatchSemaphore(value: 0)

    var port: UInt16 { server.port }

    init(body: Data, stallSeconds: TimeInterval) throws {
        self.body = body
        self.stallSeconds = stallSeconds
        self.server = try LoopbackHTTPServer { [weak self] connection, _ in
            self?.handle(connection)
        }
    }

    private func handle(_ connection: NWConnection) {
        requestArrived.signal()
        var head = "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: video/webm\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        head += "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] _ in
            self?.headersSent.signal()
        })
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                self?.clientClosed.signal()
            }
        }
        let stallNanoseconds = UInt64(max(0, stallSeconds) * 1_000_000_000)
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: stallNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.lock.lock()
            let isStopped = self.stopped
            self.lock.unlock()
            guard !isStopped else {
                connection.cancel()
                return
            }
            connection.send(content: self.body, completion: .contentProcessed { _ in })
            // Leave the connection open briefly so the tiny body can drain
            // before FIN; FFmpeg knows the length from Content-Length.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled {
                connection.cancel()
            }
        }
        lock.lock()
        if stopped {
            lock.unlock()
            task.cancel()
            connection.cancel()
            return
        }
        sendTasks.append(task)
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopped = true
        let tasks = sendTasks
        sendTasks.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
        server.stop()
    }

    deinit {
        stop()
    }
}

@MainActor
final class PlayerLoopbackPlaybackTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() async throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    private func makeController() async throws -> PlayerController {
        let storeDirectory = try TorrentTestSupport.makeTemporaryDirectory("loopback-store")
        let cacheDirectory = try TorrentTestSupport.makeTemporaryDirectory("loopback-cache")
        temporaryDirectories.append(storeDirectory)
        temporaryDirectories.append(cacheDirectory)
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let torrentEngine = FakeTorrentEngine()
        let cache = StreamCacheManager(
            engine: torrentEngine,
            profileManager: profileManager,
            cacheDirectory: cacheDirectory
        )
        let keepAlive = BackgroundDownloadKeepAlive(
            driver: SpySilentAudioDriver(),
            isEnabled: true
        )
        let stream = Vesper.Stream(
            id: "direct-loopback",
            title: "Loopback",
            source: .direct(url: URL(string: "http://127.0.0.1:1/stream")!)
        )
        let ranked = RankedStream(
            stream: stream,
            guardDecision: .allowed,
            isLocalDownload: false,
            score: 1_000
        )
        return PlayerController(
            title: Title(tmdbID: 9, name: "Loopback Test"),
            initialStream: ranked,
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    // MARK: - Options

    func testLoopbackOptionsOmitReadTimeoutWhileRemoteKeepsExistingValues() {
        let referer = "https://source.example/watch"
        let loopbackURL = URL(string: "http://127.0.0.1:45678/torrents/1/stream/0")!
        let loopback = KSPlayerContainerView.Coordinator.makePlaybackOptions(
            url: loopbackURL,
            startTime: 42,
            headers: ["Referer": referer]
        )
        XCTAssertNil(loopback.formatContextOptions["rw_timeout"])
        XCTAssertEqual(loopback.formatContextOptions["reconnect_delay_max"] as? Int, 5)
        XCTAssertEqual(loopback.formatContextOptions["reconnect"] as? Int, 1)
        XCTAssertEqual(loopback.formatContextOptions["multiple_requests"] as? Int, 1)
        XCTAssertEqual(loopback.formatContextOptions["probesize"] as? Int, 1_000_000)
        XCTAssertEqual(loopback.formatContextOptions["analyzeduration"] as? Int, 1_000_000)
        XCTAssertEqual(loopback.startPlayTime, 42, accuracy: 0.0001)
        XCTAssertEqual(
            loopback.formatContextOptions["headers"] as? String,
            "Referer:\(referer)\r\n"
        )

        let remoteURL = URL(string: "https://cdn.example/movie.mp4")!
        let remote = KSPlayerContainerView.Coordinator.makePlaybackOptions(
            url: remoteURL,
            startTime: 0,
            headers: [:]
        )
        XCTAssertEqual(remote.formatContextOptions["rw_timeout"] as? Int, 15_000_000)
        XCTAssertEqual(remote.formatContextOptions["reconnect_delay_max"] as? Int, 5)
        XCTAssertEqual(remote.formatContextOptions["reconnect_streamed"] as? Int, 1)
        XCTAssertEqual(remote.formatContextOptions["reconnect_on_network_error"] as? Int, 1)
    }

    func testLoopbackDetectionCoversLocalHostAliasesOnly() {
        XCTAssertTrue(
            KSPlayerContainerView.Coordinator.isLoopbackURL(
                URL(string: "http://127.0.0.1:8080/a")!
            )
        )
        XCTAssertTrue(
            KSPlayerContainerView.Coordinator.isLoopbackURL(
                URL(string: "http://localhost:8080/a")!
            )
        )
        XCTAssertTrue(
            KSPlayerContainerView.Coordinator.isLoopbackURL(
                URL(string: "http://[::1]:8080/a")!
            )
        )
        XCTAssertFalse(
            KSPlayerContainerView.Coordinator.isLoopbackURL(
                URL(string: "http://127.0.0.1.example.com/a")!
            )
        )
        XCTAssertFalse(
            KSPlayerContainerView.Coordinator.isLoopbackURL(
                URL(string: "https://cdn.example.com/a")!
            )
        )
    }

    func testOnlyOnlineVideosAreCachedAndAReloadKeepsThem() async throws {
        let coordinator = KSPlayerContainerView.Coordinator(controller: try await makeController())
        let url = URL(string: "https://example.com/film.mkv")!
        let cache = coordinator.streamCache(for: url)
        XCTAssertNotNil(cache)
        XCTAssertTrue(coordinator.streamCache(for: url) === cache)
        XCTAssertFalse(coordinator.streamCache(for: URL(string: "https://example.com/other.mkv")!) === cache)
        XCTAssertNil(coordinator.streamCache(for: URL(string: "http://127.0.0.1:80/film.mkv")!))
        XCTAssertNil(coordinator.streamCache(for: URL(fileURLWithPath: "/film.mkv")))
    }

    // MARK: - Real FFmpeg open against a stalled loopback server

    func testLoopbackOpenSurvivesLongerThanOldReadTimeout() async throws {
        let oldNoProxy = getenv("no_proxy").map { String(cString: $0) }
        unsetenv("no_proxy")
        let server = try StallingHTTPServer(body: TinyVideoFixture.data, stallSeconds: 16)
        defer {
            server.stop()
            if let oldNoProxy {
                setenv("no_proxy", oldNoProxy, 1)
            } else {
                unsetenv("no_proxy")
            }
        }
        let controller = try await makeController()
        let coordinator = KSPlayerContainerView.Coordinator(controller: controller)
        let url = URL(string: "http://127.0.0.1:\(server.port)/torrents/1/stream/0")!

        let started = Date()
        coordinator.load(url: url, headers: [:], startTime: 0)
        let opened = await waitUntil(timeout: 25) {
            controller.duration > 0
        }
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertTrue(
            opened,
            "a loopback open must wait out a 16 s header/body stall; duration=\(coordinator.duration) error=\(String(describing: controller.errorMessage))"
        )
        XCTAssertGreaterThanOrEqual(elapsed, 15.5, "the server must have stalled past the old 15 s limit")
        XCTAssertEqual(controller.duration, 2.0, accuracy: 0.05)
        XCTAssertNil(controller.errorMessage)
        let noProxy = getenv("no_proxy").map { String(cString: $0) } ?? ""
        XCTAssertTrue(
            noProxy.split(separator: ",").contains("127.0.0.1"),
            "KSPlayer must exempt loopback from any system HTTP proxy"
        )
        coordinator.stop()
    }

    func testStoppingPlaybackInterruptsBlockedLoopbackOpenQuickly() async throws {
        let server = try StallingHTTPServer(body: TinyVideoFixture.data, stallSeconds: 20)
        defer { server.stop() }
        let controller = try await makeController()
        let coordinator = KSPlayerContainerView.Coordinator(controller: controller)
        let url = URL(string: "http://127.0.0.1:\(server.port)/torrents/1/stream/0")!

        coordinator.load(url: url, headers: [:], startTime: 0)
        let sentHeaders = server.headersSent.wait(timeout: .now() + 5) == .success
        XCTAssertTrue(sentHeaders, "FFmpeg should connect and read response headers")
        XCTAssertEqual(controller.duration, 0, accuracy: 0.0001)

        let stopStarted = Date()
        coordinator.stop()
        let stopElapsed = Date().timeIntervalSince(stopStarted)
        XCTAssertLessThan(stopElapsed, 1.0, "stop() must return promptly")

        let sawClose = server.clientClosed.wait(timeout: .now() + 3) == .success
        XCTAssertTrue(
            sawClose,
            "stop() must interrupt the blocked open through the FFmpeg interrupt callback"
        )
    }

    // MARK: - A connection that breaks in the middle

    /// The Matroska demuxer calls a refused reconnect "end of file". That must
    /// not look like the end of the film.
    func testServerRefusingHalfwayIsAnErrorAndNotTheEnd() async throws {
        let body = TinyVideoFixture.data
        let sent = body.count * 2 / 3
        let server = try LoopbackHTTPServer { connection, head in
            let isFirst = !head.contains("Range: bytes=") || head.contains("Range: bytes=0-")
            var reply = Data()
            if isFirst {
                reply.append(Data("""
                HTTP/1.1 200 OK\r
                Content-Type: video/webm\r
                Content-Length: \(body.count)\r
                Accept-Ranges: bytes\r
                Connection: close\r
                \r

                """.utf8))
                reply.append(body.prefix(sent))
            } else {
                reply.append(Data("""
                HTTP/1.1 403 Forbidden\r
                Content-Length: 0\r
                Connection: close\r
                \r

                """.utf8))
            }
            connection.send(content: reply, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in })
        }
        defer { server.stop() }
        let controller = try await makeController()
        let coordinator = KSPlayerContainerView.Coordinator(controller: controller)
        let url = URL(string: "http://127.0.0.1:\(server.port)/video.webm")!

        coordinator.load(url: url, headers: [:], startTime: 0)
        let stopped = await waitUntil(timeout: 20) { controller.errorMessage != nil }

        XCTAssertTrue(stopped, "a refused reconnect must show an error")
        XCTAssertFalse(controller.didReachEnd)
        coordinator.stop()
    }
}
