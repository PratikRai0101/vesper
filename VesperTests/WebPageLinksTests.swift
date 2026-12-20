import XCTest
@testable import Vesper

@MainActor
final class WebPageLinksTests: XCTestCase {
    private var directory: URL!
    private let pageLink = URL(string: "https://host.example/drive/abc123?token=secret")!

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()
        directory = try TorrentTestSupport.makeTemporaryDirectory("web-page-links")
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeLinks(now: @escaping () -> Date = Date.init) -> WebPageLinks {
        WebPageLinks(directory: directory, session: MockURLProtocol.makeSession(), now: now)
    }

    private func serve(_ body: String, type: String, status: Int = 200) {
        MockURLProtocol.setHandler { _ in
            .init(statusCode: status, headers: ["Content-Type": type], body: Data(body.utf8))
        }
    }

    // MARK: - Checking

    func testRecognisesAWebPageAndAsksOnlyForItsStart() async {
        serve("\n<!DOCTYPE html><html></html>", type: "text/html; charset=utf-8")
        let isPage = await makeLinks().opensWebPage(pageLink, headers: ["Referer": "https://a.example"])
        XCTAssertTrue(isPage)
        XCTAssertEqual(MockURLProtocol.requests.first?.header("Range"), "bytes=0-1023")
        XCTAssertEqual(MockURLProtocol.requests.first?.header("Referer"), "https://a.example")
    }

    func testAnythingDoubtfulIsNotAWebPage() async {
        let links = makeLinks()
        serve("#EXTM3U\n", type: "text/html")
        let playlist = await links.opensWebPage(pageLink, headers: [:])
        XCTAssertFalse(playlist)
        serve("<?xml version=\"1.0\"?><MPD></MPD>", type: "text/html")
        let dash = await links.opensWebPage(pageLink, headers: [:])
        XCTAssertFalse(dash)
        serve("<html></html>", type: "video/mp4")
        let video = await links.opensWebPage(pageLink, headers: [:])
        XCTAssertFalse(video)
        serve("<html></html>", type: "text/html", status: 404)
        let missing = await links.opensWebPage(pageLink, headers: [:])
        XCTAssertFalse(missing)
        MockURLProtocol.setHandler { _ in throw URLError(.timedOut) }
        let failed = await links.opensWebPage(pageLink, headers: [:])
        XCTAssertFalse(failed)
    }

    // MARK: - Remembering

    func testRemembersTheKindOfLinkWithoutItsAddress() throws {
        let links = makeLinks()
        links.remember(pageLink)
        let reloaded = makeLinks()
        XCTAssertTrue(reloaded.contains(URL(string: "https://HOST.example/drive/other")!))
        XCTAssertFalse(reloaded.contains(URL(string: "https://host.example/video/abc123")!))
        let saved = try String(
            contentsOf: directory.appendingPathComponent("web-page-links.json"),
            encoding: .utf8
        )
        XCTAssertFalse(saved.contains("abc123"))
        XCTAssertFalse(saved.contains("secret"))

        reloaded.forget(pageLink)
        XCTAssertFalse(makeLinks().contains(pageLink))
    }

    func testForgetsAfterAWeekAndIgnoresPlainHTTP() {
        var date = Date(timeIntervalSince1970: 1_000_000)
        let links = makeLinks(now: { date })
        links.remember(pageLink)
        date.addTimeInterval(6 * 86_400)
        XCTAssertTrue(links.contains(pageLink))
        date.addTimeInterval(2 * 86_400)
        XCTAssertFalse(links.contains(pageLink))

        let plain = URL(string: "http://host.example/drive/abc")!
        links.remember(plain)
        XCTAssertFalse(links.contains(plain))
    }

    // MARK: - Ranking

    private func stream(_ id: String, _ url: String, quality: String) -> Vesper.Stream {
        Vesper.Stream(id: id, source: .direct(url: URL(string: url)!), quality: quality)
    }

    func testWebPageLinksRankLastAndNeverAutoPlay() {
        let links = makeLinks()
        links.remember(pageLink)
        let ranker = StreamRanker(networkGuard: P2PNetworkGuard(snapshotProvider: { P2PNetworkSnapshot() }))
        let page = stream("page", "https://host.example/drive/new", quality: "2160p")
        let video = stream("video", "https://cdn.example/movie.mkv", quality: "480p")

        let ranked = ranker.rank(
            candidates: [page, video], settings: AppSettings(), opensWebPage: links.contains
        )
        XCTAssertEqual(ranked.map(\.stream.id), ["video", "page"])
        XCTAssertEqual(ranker.pickAutoPlayStream(from: ranked)?.stream.id, "video")

        let onlyPage = ranker.rank(
            candidates: [page], settings: AppSettings(), opensWebPage: links.contains
        )
        guard case .openPicker(let message) = StreamStartPolicy.decide(
            rankedStreams: onlyPage, streamStartMode: .autoPlay
        ) else { return XCTFail("A web page must not auto-play") }
        XCTAssertTrue(message?.contains("web page") == true)
    }

    // MARK: - Player

    private func startPlayer(
        _ mock: MockPlayerEngine,
        links: WebPageLinks,
        delay: TimeInterval
    ) async throws -> PlayerController {
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: directory.appendingPathComponent("store")
        )
        let controller = PlayerController(
            title: Title(tmdbID: 550, name: "Test", kind: .movie, runtimeMinutes: 120),
            initialStream: RankedStream(
                stream: Vesper.Stream(id: "page", source: .direct(url: pageLink)),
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
            subtitleSession: MockURLProtocol.makeSession(),
            recoveryBackoffBase: 0.05,
            webPageLinks: links,
            webPageCheckDelay: delay
        )
        controller.attachEngine(mock)
        await controller.start()
        return controller
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func testPlayerExplainsAWebPageAndStopsReconnecting() async throws {
        serve("<html></html>", type: "text/html")
        let mock = MockPlayerEngine()
        let links = makeLinks()
        let controller = try await startPlayer(mock, links: links, delay: 60)

        controller.handlePlaybackError("avformat can't open input")
        let explained = await waitUntil {
            controller.errorMessage == PlaybackErrorKind.webPage.plainMessage
        }
        XCTAssertTrue(explained)
        XCTAssertFalse(controller.isRecoveringFromDrop)
        XCTAssertTrue(controller.currentStream.opensWebPage)
        XCTAssertTrue(links.contains(pageLink))

        let loads = mock.loadCount
        controller.handlePlaybackError("connection refused")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(mock.loadCount, loads)
        XCTAssertEqual(controller.errorMessage, PlaybackErrorKind.webPage.plainMessage)

        // Try Again really tries again, and a link that plays is forgiven.
        await controller.retryPlayback()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(mock.loadCount, loads + 1)
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        XCTAssertFalse(controller.currentStream.opensWebPage)
        XCTAssertFalse(links.contains(pageLink))
        await controller.close()
    }

    func testSilentLinkIsCheckedWithoutWaitingForAnError() async throws {
        serve("<html></html>", type: "text/html")
        let controller = try await startPlayer(MockPlayerEngine(), links: makeLinks(), delay: 0.05)
        let explained = await waitUntil {
            controller.errorMessage == PlaybackErrorKind.webPage.plainMessage
        }
        XCTAssertTrue(explained)
        await controller.close()
    }

    func testPlayingStreamIsNeverChecked() async throws {
        serve("<html></html>", type: "text/html")
        let links = makeLinks()
        let controller = try await startPlayer(MockPlayerEngine(), links: links, delay: 0.1)
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(controller.errorMessage)
        XCTAssertFalse(links.contains(pageLink))
        await controller.close()
    }
}
