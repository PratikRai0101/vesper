import XCTest
@testable import Vesper

@MainActor
final class PlaybackLogTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = try TorrentTestSupport.makeTemporaryDirectory("playback-log")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    func testKeepsTheNewestEventsAcrossLaunches() async {
        let log = PlaybackLog(directory: directory)
        for peers in 0..<250 {
            await log.record(.init(kind: .load, source: "torrent", peers: peers))
        }
        await log.write()
        let next = PlaybackLog(directory: directory)
        await next.record(.init(kind: .close, source: "file"))
        await next.write()
        let events = await PlaybackLog(directory: directory).load()
        XCTAssertEqual(events.count, 200)
        XCTAssertEqual(events.first?.peers, 51)
        XCTAssertEqual(events.last?.kind, .close)
    }

    func testWritesByItself() async throws {
        let log = PlaybackLog(directory: directory, writeDelay: .milliseconds(10))
        await log.record(.init(kind: .load, source: "file"))
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: log.fileURL.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let saved = await PlaybackLog(directory: directory).load()
        XCTAssertEqual(saved.count, 1)
    }

    func testFailedStreamIsLoggedWithoutItsAddress() async throws {
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: directory.appendingPathComponent("store")
        )
        let log = PlaybackLog(directory: directory)
        let address = "https://user:pass@cdn.example.com:8443/private/movie.mkv?token=secret"
        let controller = PlayerController(
            title: Title(tmdbID: 550, name: "Hidden Title", kind: .movie, runtimeMinutes: 120),
            initialStream: RankedStream(
                stream: Vesper.Stream(
                    id: "direct",
                    source: .direct(url: URL(string: address)!),
                    headers: ["Cookie": "session-cookie"]
                ),
                guardDecision: .allowed, isLocalDownload: false, score: 1
            ),
            profileManager: profileManager,
            streamCacheManager: StreamCacheManager(
                engine: FakeTorrentEngine(),
                profileManager: profileManager,
                cacheDirectory: directory.appendingPathComponent("cache")
            ),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(), isEnabled: false
            ),
            maxRecoveryAttempts: 0,
            playbackLog: log
        )
        controller.attachEngine(MockPlayerEngine())
        await controller.start()
        controller.handlePlaybackError(NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorTimedOut,
            userInfo: [NSLocalizedDescriptionKey: "Could not open \(address)"]
        ))
        await controller.close()
        await controller.flushPlaybackLog()
        await log.write()

        let events = await log.load()
        XCTAssertEqual(events.map(\.kind), [.load, .error, .close])
        XCTAssertEqual(events[1].host, "cdn.example.com")
        XCTAssertEqual(events[1].error, "timedOut")
        XCTAssertEqual(events[1].errorCode, NSURLErrorTimedOut)
        let text = try String(contentsOf: log.fileURL, encoding: .utf8)
        for secret in ["://", "pass", "8443", "private", "movie.mkv", "token", "secret", "ookie", "Hidden"] {
            XCTAssertFalse(text.contains(secret), "The log must not contain \(secret)")
        }
    }
}
