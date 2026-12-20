import XCTest
@testable import Vesper

@MainActor
final class RememberedStreamTests: XCTestCase {
    private var temporaryDirectories: [URL] = []
    private let packHash = String(repeating: "a", count: 40)
    private let series = Title(
        tmdbID: 1399,
        externalIDs: ExternalIDs(imdbID: "tt0944947"),
        name: "Show",
        kind: .series
    )

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func episode(_ number: Int) -> Episode {
        Episode(titleID: series.id, seasonNumber: 1, episodeNumber: number, name: "Episode \(number)")
    }

    private func direct(
        _ name: String,
        provider: String = "addon.one",
        quality: String = "1080p",
        hdr: String? = nil
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: "\(provider):\(name)",
            title: name,
            source: .direct(url: URL(string: "https://cdn.example.com/\(UUID().uuidString)?token=secret")!),
            providerKind: .addon,
            providerID: provider,
            quality: quality,
            hdrFormat: hdr
        )
    }

    private func torrent(
        hash: String,
        index: Int?,
        file: String?,
        provider: String = "addon.one"
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: "\(provider):\(hash):\(index ?? -1)",
            title: file,
            source: .torrent(
                magnetURI: "magnet:?xt=urn:btih:\(hash)",
                infoHash: hash,
                fileIndex: index,
                fileName: file
            ),
            providerKind: .addon,
            providerID: provider,
            quality: "1080p"
        )
    }

    private func ranked(_ streams: [Vesper.Stream]) -> [RankedStream] {
        streams.map {
            RankedStream(stream: $0, guardDecision: .allowed, isLocalDownload: false, score: 1)
        }
    }

    private func remembered(_ stream: Vesper.Stream, episode number: Int) throws -> RememberedStream {
        try XCTUnwrap(
            RememberedStream(stream: stream, titleID: series.id, episodeID: episode(number).id)
        )
    }

    private func makeContainer(isVPNActive: Bool = true) async throws -> AppContainer {
        func directory(_ label: String) throws -> URL {
            let url = try TorrentTestSupport.makeTemporaryDirectory(label)
            temporaryDirectories.append(url)
            return url
        }
        let container = AppContainer(
            localStore: LocalStore(baseDirectory: try directory("store")),
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true),
            p2pGuard: P2PNetworkGuard(snapshotProvider: {
                P2PNetworkSnapshot(
                    isConnected: true,
                    isCellular: false,
                    isWiFi: true,
                    isVPNActive: isVPNActive,
                    activeVPNInterfaces: isVPNActive ? ["utun4"] : []
                )
            }),
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            downloadsDirectory: try directory("downloads"),
            cacheDirectory: try directory("cache")
        )
        await container.bootstrap()
        for name in ["one", "two"] {
            try await container.profileManager.upsertAddon(
                Addon(
                    id: "addon.\(name)",
                    name: name,
                    manifestURL: URL(string: "https://\(name).example.com/manifest.json")!,
                    resources: ["stream"],
                    types: ["series"],
                    isEnabled: true
                )
            )
        }
        return container
    }

    /// Addon "one" lists what `names` gives for an Episode; "two" answers
    /// later with a better-ranked Stream.
    private func serve(_ names: @escaping (String) -> [String]) {
        MockURLProtocol.setHandler { request in
            guard request.path.hasPrefix("/stream/") else {
                return MockURLProtocol.Stub.json("{}")
            }
            if request.url.host == "two.example.com" {
                return MockURLProtocol.Stub.json(
                    #"{"streams":[{"url":"https://two.example.com/4k.mkv","title":"Show 2160p"}]}"#,
                    delay: 0.4
                )
            }
            let entries = names(request.path).enumerated().map { index, name in
                #"{"url":"https://one.example.com/\#(index).mkv","title":"\#(name)"}"#
            }
            return MockURLProtocol.Stub.json("{\"streams\":[\(entries.joined(separator: ","))]}")
        }
    }

    private func remember(_ stream: RememberedStream, episode number: Int, in container: AppContainer) async throws {
        let profileID = try XCTUnwrap(container.profileManager.activeProfileID)
        try await container.profileManager.upsertWatchProgress(
            WatchProgress(
                profileID: profileID,
                target: .episode(titleID: series.id, seasonNumber: 1, episodeNumber: number),
                positionSeconds: 100,
                durationSeconds: 1_000
            ),
            title: series,
            stream: stream
        )
    }

    private func started(_ start: StreamStart) -> Vesper.Stream? {
        guard case .autoPlay(let ranked, _) = start.outcome else { return nil }
        return ranked.stream
    }

    // MARK: - Matching

    func testNextEpisodeMatchesSameReleaseFromSameSource() throws {
        let watched = try remembered(direct("Show.S01E01.Pilot.1080p.WEB.x265-GRP"), episode: 1)
        let wanted = direct("Show.S01E02.Winter.1080p.WEB.x265-GRP")
        let match = watched.bestMatch(
            in: ranked([
                direct("Show.S01E02.1080p.BluRay.x264-OTHER"),
                direct("Show.S01E02.Winter.2160p.WEB.x265-GRP", quality: "2160p"),
                direct("Show.S01E02.Winter.1080p.WEB.x265-GRP", provider: "addon.two"),
                wanted
            ]),
            episodeID: episode(2).id
        )
        XCTAssertEqual(match?.stream, wanted)
    }

    func testNoMatchWithoutTheSameSourceAndQuality() throws {
        let watched = try remembered(direct("Show 1080p"), episode: 1)
        XCTAssertNil(watched.bestMatch(
            in: ranked([direct("Show 720p", quality: "720p"), direct("Show 1080p", provider: "addon.two")]),
            episodeID: episode(2).id
        ))
    }

    func testSeasonPackMatchesNextFileButNeverTheSameOne() throws {
        let first = torrent(hash: packHash, index: 0, file: "Show.S01E01.mkv")
        let second = torrent(hash: packHash, index: 1, file: "Show.S01E02.mkv", provider: "addon.two")
        let unnamed = torrent(hash: packHash, index: nil, file: nil)
        let watched = try remembered(first, episode: 1)

        XCTAssertEqual(
            watched.bestMatch(in: ranked([first, unnamed, second]), episodeID: episode(2).id)?.stream,
            second
        )
        XCTAssertNil(watched.bestMatch(in: ranked([first, unnamed]), episodeID: episode(2).id))
        XCTAssertEqual(
            watched.bestMatch(in: ranked([second, first]), episodeID: episode(1).id)?.stream.isTorrent,
            true
        )
    }

    func testBlockedAndWebPageStreamsNeverMatch() throws {
        let stream = direct("Show 1080p")
        let watched = try remembered(stream, episode: 1)
        var candidates = ranked([stream])
        candidates[0].opensWebPage = true
        XCTAssertNil(watched.bestMatch(in: candidates, episodeID: episode(1).id))
    }

    // MARK: - Storage

    func testDirectAddressIsNotSaved() throws {
        let data = try JSONEncoder().encode(try remembered(direct("Show 1080p"), episode: 1))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("example.com"))
        XCTAssertFalse(text.contains("secret"))
    }

    func testEpisodeKeepsItsOwnStreamAndOthersUseTheLatest() throws {
        var state = ProfileState()
        let one = try remembered(direct("A"), episode: 1)
        let two = try remembered(direct("B"), episode: 2)
        state.remember(one)
        state.remember(two)
        XCTAssertEqual(state.rememberedStream(titleID: series.id, episodeID: episode(1).id), one)
        XCTAssertEqual(state.rememberedStream(titleID: series.id, episodeID: episode(3).id), two)
        XCTAssertNil(state.rememberedStream(titleID: "other", episodeID: nil))

        for number in 3...30 { state.remember(try remembered(direct("C"), episode: number)) }
        XCTAssertEqual(state.rememberedStreams.count, RememberedStream.limitPerTitle)
    }

    func testStateSurvivesRoundTripAndOlderFiles() throws {
        var state = ProfileState()
        state.remember(try remembered(torrent(hash: packHash, index: 0, file: "a.mkv"), episode: 1))
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ProfileState.self, from: data), state)
        XCTAssertEqual(
            try JSONDecoder().decode(ProfileState.self, from: Data("{}".utf8)).rememberedStreams,
            []
        )
    }

    // MARK: - Starting

    func testPickerOpensUntilAStreamWasWatched() async throws {
        let container = try await makeContainer()
        XCTAssertFalse(container.startsWithoutPicker(title: series, episode: episode(1)))
        let start = await container.prepareStreamStart(title: series, episode: episode(1))
        XCTAssertEqual(start.outcome, .openPicker(message: nil))
    }

    func testResumingATorrentStartsWithoutSearching() async throws {
        let container = try await makeContainer()
        let stream = torrent(hash: packHash, index: 4, file: "Show.S01E01.mkv")
        try await remember(remembered(stream, episode: 1), episode: 1, in: container)

        XCTAssertTrue(container.startsWithoutPicker(title: series, episode: episode(1)))
        let start = await container.prepareStreamStart(title: series, episode: episode(1))
        XCTAssertEqual(started(start)?.source, stream.source)
        XCTAssertEqual(start.search?.candidates, [])
    }

    func testBlockedTorrentOpensPickerWithReason() async throws {
        let container = try await makeContainer(isVPNActive: false)
        var settings = container.profileManager.settings
        settings.vpnOnlyP2P = true
        try await container.profileManager.updateSettings(settings)
        let stream = torrent(hash: packHash, index: 4, file: "Show.S01E01.mkv")
        try await remember(remembered(stream, episode: 1), episode: 1, in: container)

        let start = await container.prepareStreamStart(title: series, episode: episode(1))
        guard case .openPicker(let message?) = start.outcome else { return XCTFail("started") }
        XCTAssertTrue(message.contains("blocked"))
    }

    func testDirectLinkIsFoundAgainBeforeSlowSourcesAnswer() async throws {
        let container = try await makeContainer()
        serve { path in
            XCTAssertTrue(path.contains("1:2"))
            return ["Show.S01E02.720p.WEB", "Show.S01E02.1080p.BluRay", "Show.S01E02.1080p.WEB-GRP"]
        }
        try await remember(
            remembered(direct("Show.S01E01.1080p.WEB-GRP"), episode: 1),
            episode: 1,
            in: container
        )

        let start = await container.prepareStreamStart(title: series, episode: episode(2))
        XCTAssertEqual(started(start)?.title, "Show.S01E02.1080p.WEB-GRP")

        // The rest of the same search still arrives.
        let search = try XCTUnwrap(start.search)
        XCTAssertEqual(search.candidates.count, 3)
        while await search.next() != nil {}
        XCTAssertEqual(search.candidates.count, 4)
    }

    func testMissingReleaseOpensPickerButNextEpisodeStillPlays() async throws {
        let container = try await makeContainer()
        serve { _ in ["Show.S01E02.720p.WEB"] }
        try await remember(
            remembered(direct("Show.S01E01.1080p.WEB"), episode: 1),
            episode: 1,
            in: container
        )

        let manual = await container.prepareStreamStart(title: series, episode: episode(2))
        guard case .openPicker(.some) = manual.outcome else { return XCTFail("started") }

        let next = await container.prepareStreamStart(title: series, episode: episode(2), mode: .autoPlay)
        XCTAssertEqual(started(next)?.title, "Show 2160p")
    }

    // MARK: - Remembering what played

    func testOnlyAStreamThatPlayedIsRemembered() async throws {
        let container = try await makeContainer()
        serve { _ in [] }
        let first = direct("Show.S01E01.1080p.WEB")
        await container.startPlayback(
            title: series,
            episode: episode(1),
            initialStream: ranked([first])[0]
        )
        let controller = try XCTUnwrap(container.activePlayerController)
        await controller.close()
        XCTAssertNil(container.profileManager.rememberedStream(for: series, episode: episode(1)))

        await container.startPlayback(
            title: series,
            episode: episode(1),
            initialStream: ranked([first])[0]
        )
        let second = try XCTUnwrap(container.activePlayerController)
        second.handleEngineState(isPlaying: true, isBuffering: false)
        await second.close()
        XCTAssertEqual(
            container.profileManager.rememberedStream(for: series, episode: episode(1)),
            try remembered(first, episode: 1)
        )
    }

    func testOfferedStreamsKeepThePlayingOneInTheList() async throws {
        let container = try await makeContainer()
        serve { _ in [] }
        let playing = torrent(hash: packHash, index: 0, file: "Show.S01E01.mkv")
        let saved = try XCTUnwrap(remembered(playing, episode: 1).torrent)
        await container.startPlayback(
            title: series,
            episode: episode(1),
            initialStream: ranked([saved])[0]
        )
        let controller = try XCTUnwrap(container.activePlayerController)
        let other = direct("Show 1080p")
        controller.offerStreams(ranked([other, playing]))
        XCTAssertEqual(controller.availableStreams.map(\.stream.id), [other.id, saved.id])
        await controller.close()
    }

    // MARK: - Start from beginning

    func testStartingFromBeginningKeepsOldPositionUntilSomethingPlays() async throws {
        let container = try await makeContainer()
        serve { _ in [] }
        let stream = direct("Show.S01E01.1080p.WEB")
        try await remember(remembered(stream, episode: 1), episode: 1, in: container)
        func saved() -> TimeInterval? { container.profileManager.watchProgress.first?.positionSeconds }

        await container.startPlayback(
            title: series,
            episode: episode(1),
            initialStream: ranked([stream])[0],
            fromBeginning: true
        )
        let first = try XCTUnwrap(container.activePlayerController)
        XCTAssertEqual(first.resumeTime, 0)
        await first.close()
        XCTAssertEqual(saved(), 100)

        await container.startPlayback(
            title: series,
            episode: episode(1),
            initialStream: ranked([stream])[0],
            fromBeginning: true
        )
        let second = try XCTUnwrap(container.activePlayerController)
        second.updatePlaybackTime(5)
        await second.close()
        XCTAssertEqual(saved(), 5)
    }

    func testAStreamThatCannotStartKeepsTheSavedPosition() async throws {
        let container = try await makeContainer(isVPNActive: false)
        serve { _ in [] }
        // Not a magnet, so preparing it fails.
        let broken = Vesper.Stream(
            id: "broken",
            source: .torrent(magnetURI: "", infoHash: nil, fileIndex: nil, fileName: nil)
        )
        try await remember(remembered(direct("Show"), episode: 1), episode: 1, in: container)
        await container.startPlayback(
            title: series,
            episode: episode(1),
            initialStream: ranked([broken])[0]
        )
        let controller = try XCTUnwrap(container.activePlayerController)
        XCTAssertNotNil(controller.errorMessage)
        await controller.close()
        XCTAssertEqual(container.profileManager.watchProgress.first?.positionSeconds, 100)
    }

    func testMarkWatchedCompletesProgress() async throws {
        let container = try await makeContainer()
        try await remember(remembered(direct("Show"), episode: 1), episode: 1, in: container)
        let progress = try XCTUnwrap(container.profileManager.watchProgress.first)
        try await container.profileManager.markWatched(progress)
        let watched = try XCTUnwrap(container.profileManager.watchProgress.first)
        XCTAssertTrue(watched.isCompleted)
        XCTAssertEqual(watched.positionSeconds, 1_000)
        XCTAssertEqual(container.profileManager.watchProgress.count, 1)
    }
}
