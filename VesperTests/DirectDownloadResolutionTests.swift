import XCTest
@testable import Vesper

@MainActor
final class DirectDownloadResolutionTests: XCTestCase {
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
        timeout: TimeInterval = 5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func makeContainer(
        transport: FakeDirectDownloadTransport
    ) async throws -> AppContainer {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        let container = AppContainer(
            localStore: LocalStore(baseDirectory: storeDirectory),
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            p2pGuard: P2PNetworkGuard(snapshotProvider: {
                P2PNetworkSnapshot(isConnected: true, isWiFi: true, isVPNActive: true, activeVPNInterfaces: ["utun4"])
            }),
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            downloadsDirectory: try makeDirectory("downloads"),
            cacheDirectory: try makeDirectory("cache"),
            directDownloadTransport: transport
        )
        await container.bootstrap()
        try await container.profileManager.upsertAddon(
            Addon(
                id: "addon.one",
                name: "one",
                manifestURL: URL(string: "https://one.example.com/manifest.json")!,
                resources: ["stream"],
                types: ["movie", "series"],
                isEnabled: true
            )
        )
        return container
    }

    private let title = Title(tmdbID: 500, name: "Show", kind: .movie)

    private func initialStream() -> Vesper.Stream {
        Stream(
            id: "addon.one:initial",
            title: "Show.2024.1080p.WEB-GRP",
            source: .direct(url: URL(string: "https://one.example.com/old-signed")!),
            providerKind: .addon,
            providerID: "addon.one",
            quality: "1080p",
            headers: ["X-Old": "yes"]
        )
    }

    func testExpiredLinkSearchesAgainThroughRememberedStreamAndContinues() async throws {
        let transport = FakeDirectDownloadTransport()
        let container = try await makeContainer(transport: transport)
        MockURLProtocol.setHandler { request in
            guard request.path.hasPrefix("/stream/") else {
                return MockURLProtocol.Stub.json("{}")
            }
            return MockURLProtocol.Stub.json(
                #"{"streams":[{"url":"https://one.example.com/new-signed","title":"Show.2024.1080p.WEB-GRP","name":"1080p"}]}"#
            )
        }
        let item = try await container.download(
            stream: initialStream(),
            title: title,
            episode: nil
        )
        XCTAssertEqual(transport.startCalls.count, 1)
        XCTAssertEqual(
            transport.startCalls.first?.request.url?.absoluteString,
            "https://one.example.com/old-signed"
        )

        await transport.fail(itemID: item.id, reason: .wire(.expiredLink(403)))
        let restarted = await waitUntil {
            transport.startCalls.count == 2
                && container.downloadManager.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(restarted, "Expired link should use Stream search and remembered matching")
        XCTAssertEqual(
            transport.startCalls.last?.request.url?.absoluteString,
            "https://one.example.com/new-signed"
        )
        XCTAssertTrue(
            MockURLProtocol.requests.contains(where: { $0.path.contains("/stream/movie/tmdb:500") }),
            "The existing Stream search must be used"
        )
        XCTAssertNil(container.downloadManager.downloads.first(where: { $0.id == item.id })?.errorMessage)

        await transport.complete(itemID: item.id, data: Data("resolved".utf8), fileName: "Show.mkv")
        let completed = await waitUntil {
            container.downloadManager.downloads.first(where: { $0.id == item.id })?.state == .completed
        }
        XCTAssertTrue(completed)
    }

    func testExpiredLinkNotFoundFailsAndTryAgainFindsItWhenSourceReturns() async throws {
        let transport = FakeDirectDownloadTransport()
        let container = try await makeContainer(transport: transport)
        MockURLProtocol.setHandler { request in
            guard request.path.hasPrefix("/stream/") else {
                return MockURLProtocol.Stub.json("{}")
            }
            return MockURLProtocol.Stub.json(#"{"streams":[]}"#)
        }
        let item = try await container.download(
            stream: initialStream(),
            title: title,
            episode: nil
        )
        await transport.fail(itemID: item.id, reason: .wire(.expiredLink(403)))
        let failed = await waitUntil {
            container.downloadManager.downloads.first(where: { $0.id == item.id })?.state == .failed
        }
        XCTAssertTrue(failed)
        let message = try XCTUnwrap(
            container.downloadManager.downloads.first(where: { $0.id == item.id })?.errorMessage
        )
        XCTAssertTrue(message.localizedCaseInsensitiveContains("expired"))
        XCTAssertTrue(message.localizedCaseInsensitiveContains("Try again"))

        MockURLProtocol.setHandler { request in
            guard request.path.hasPrefix("/stream/") else {
                return MockURLProtocol.Stub.json("{}")
            }
            return MockURLProtocol.Stub.json(
                #"{"streams":[{"url":"https://one.example.com/returned-signed","title":"Show.2024.1080p.WEB-GRP","name":"1080p"}]}"#
            )
        }
        try await container.downloadManager.resume(id: item.id)
        let retried = await waitUntil {
            transport.startCalls.count == 2
                && container.downloadManager.downloads.first(where: { $0.id == item.id })?.state == .downloading
        }
        XCTAssertTrue(retried)
        XCTAssertEqual(
            transport.startCalls.last?.request.url?.absoluteString,
            "https://one.example.com/returned-signed"
        )
    }
}
