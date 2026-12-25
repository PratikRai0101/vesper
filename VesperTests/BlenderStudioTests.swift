import XCTest
@testable import Vesper

final class BlenderStudioTests: XCTestCase {
    func testASeriesSharingAFilmsTMDBNumberIsNotABlenderFilm() throws {
        let number = try XCTUnwrap(BlenderStudioCatalog.films.compactMap(\.tmdbID).first)
        XCTAssertNotNil(BlenderStudioCatalog.film(matching: Title(tmdbID: number, name: "Film", kind: .movie)))
        XCTAssertNil(BlenderStudioCatalog.film(matching: Title(tmdbID: number, name: "Series", kind: .series)))
    }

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

    private func fixtureData(_ name: String) throws -> Data {
        let bundle = Bundle(for: Self.self)
        let url = bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
            ?? bundle.url(forResource: name, withExtension: "json")
        return try Data(contentsOf: try XCTUnwrap(url, "Missing fixture \(name).json"))
    }

    private func fixtureVideoList() throws -> BlenderStudioFileList {
        let video = try BlenderStudioParser.parseVideo(try fixtureData("peerTube-video"))
        let captions = BlenderStudioParser.parseCaptions(
            try fixtureData("peerTube-captions"),
            baseURL: URL(string: "https://video.blender.org/api/v1/videos/")!
        )
        return BlenderStudioFileList(
            files: video.files,
            captions: captions,
            downloadEnabled: video.downloadEnabled
        )
    }

    // MARK: - Catalog

    func testCatalogIsCompleteAndIdsAreUnique() {
        let films = BlenderStudioCatalog.films
        XCTAssertEqual(films.count, 18)

        let expectedUUIDs: [String: String?] = [
            "Sintel": "0eb052d0-fd51-43e6-aa33-ecdbf77a5d40",
            "Big Buck Bunny": "6402b77c-b61f-4a06-96ca-c8420a2becf4",
            "Elephants Dream": "cccc3e60-0291-4ecc-aa56-39b2e2c7d0d5",
            "Tears of Steel": "8533ea43-4271-4a57-9694-e9d0b35e1aa1",
            "Caminandes 2: Gran Dillama": "fb70d459-48d2-4db5-adba-813c84f9200a",
            "Caminandes 3: Llamigos": "23f3ef79-15dc-44c5-aa45-cf92e78a4509",
            "Caminandes 1: Llama Drama": nil,
            "Cosmos Laundromat": "f507dfdc-e73e-45a4-9778-d758cbe1ce96",
            "Glass Half": "64222c8a-c4c7-4b3b-9850-7fb2078edcf6",
            "Agent 327: Operation Barbershop": "264ff760-803e-430e-8d81-15648e904183",
            "The Daily Dweebs": "7b2eff2a-35f2-4403-9d88-d0dd6e4b5ba1",
            "HERO": "3eb93cab-79a2-4fd5-a636-d42e5c59ddea",
            "Spring": "3d95fb3d-c866-42c8-9db1-fe82f48ccb95",
            "Coffee Run": "ff8fe61b-026f-4f07-b66b-2a790d6f6ab1",
            "Sprite Fright": "a69d68a5-a0e0-4a80-9d66-49f093c97aaf",
            "Charge": "04da454b-9893-4184-98f3-248d00625efe",
            "Wing It!": "bd0084a5-1d26-4816-ab5e-1bad9e2fb990",
            "Singularity": "1ba07bbb-1456-4293-99a6-833fa450eda0"
        ]
        XCTAssertEqual(Set(films.map(\.title)), Set(expectedUUIDs.keys))
        for film in films {
            XCTAssertEqual(film.uuid, expectedUUIDs[film.title] ?? nil, film.title)
            XCTAssertGreaterThan(film.tmdbID, 0, film.title)
            XCTAssertGreaterThan(film.minutes, 0, film.title)
            XCTAssertFalse(film.overview.isEmpty, film.title)
            XCTAssertNotNil(film.imdbID, film.title)
            XCTAssertNotNil(film.posterPath, film.title)
            XCTAssertNotNil(film.backdropPath, film.title)
            XCTAssertEqual(film.credit, "© Blender Foundation | studio.blender.org, \(film.licence)")
            XCTAssertFalse(film.licence.isEmpty, film.title)
        }

        XCTAssertEqual(Set(films.map(\.id)).count, films.count)
        XCTAssertEqual(Set(films.map(\.tmdbID)).count, films.count)
        XCTAssertEqual(Set(films.compactMap(\.imdbID)).count, films.count)

        XCTAssertEqual(BlenderStudioCatalog.caminandes.episodes.count, 3)
        XCTAssertEqual(BlenderStudioCatalog.gridItems.count, 16)
        XCTAssertEqual(BlenderStudioCatalog.gridItems.filter { $0.series != nil }.count, 1)
        XCTAssertFalse(BlenderStudioCatalog.gridItems.contains { $0.film?.seriesID == "caminandes" })
        XCTAssertTrue(BlenderStudioCatalog.headline().hasPrefix("Fifteen short films and a little series, free for everyone."))
    }

    func testEveryFilmHasABundledFileList() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "BlenderStudioFiles", withExtension: "json"))
        let data = try XCTUnwrap(url.asData())
        let lists = try BlenderStudioBundled.decode(data)
        XCTAssertEqual(lists.count, BlenderStudioCatalog.films.count)
        for film in BlenderStudioCatalog.films {
            let list = try XCTUnwrap(lists[film.fileKey], film.title)
            XCTAssertFalse(list.files.isEmpty, film.title)
            XCTAssertTrue(list.files.allSatisfy { $0.width > 0 && $0.height > 0 && $0.sizeBytes > 0 }, film.title)
        }
        let spr = try XCTUnwrap(lists["a69d68a5-a0e0-4a80-9d66-49f093c97aaf"])
        XCTAssertEqual(spr.captions.map(\.languageID), ["en", "de", "es", "it"])
        XCTAssertFalse(try XCTUnwrap(lists["1ba07bbb-1456-4293-99a6-833fa450eda0"]).downloadEnabled)
    }

    // MARK: - Parsing

    func testParserReadsSavedJSONWithoutNetwork() throws {
        let video = try BlenderStudioParser.parseVideo(try fixtureData("peerTube-video"))
        XCTAssertEqual(video.files.count, 2)
        XCTAssertFalse(video.downloadEnabled)
        XCTAssertEqual(video.files[0].label, "1080p")
        XCTAssertEqual(video.files[0].width, 1920)
        XCTAssertEqual(video.files[0].height, 804)
        XCTAssertEqual(video.files[0].sizeBytes, 110581245)
        XCTAssertEqual(video.files[0].fps, 24)
        XCTAssertEqual(video.files[1].label, "720p")

        let captions = BlenderStudioParser.parseCaptions(
            try fixtureData("peerTube-captions"),
            baseURL: URL(string: "https://video.blender.org/api/v1/videos/")!
        )
        XCTAssertEqual(captions.count, 4)
        XCTAssertEqual(captions.map(\.languageID), ["en", "de", "es", "it"])
        XCTAssertEqual(captions[0].label, "English")
        XCTAssertEqual(captions[0].url.absoluteString, "https://video.blender.org/object-storage/captions/en.vtt")
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
    }

    func testStreamMappingCarriesQualitySizeFPSAndCaptions() throws {
        let film = try XCTUnwrap(BlenderStudioCatalog.film(id: "sprite-fright"))
        let streams = BlenderStudioStreamMapper.streams(for: film, list: try fixtureVideoList())
        XCTAssertEqual(streams.count, 2)
        let first = try XCTUnwrap(streams.first)
        XCTAssertEqual(first.providerKind, .studio)
        XCTAssertEqual(first.providerID, BlenderStudioSource.providerID)
        XCTAssertEqual(first.quality, "1080p")
        XCTAssertEqual(first.sizeBytes, 110581245)
        XCTAssertEqual(first.fps, 24)
        XCTAssertEqual(first.subtitles.count, 4)
        XCTAssertEqual(first.subtitles.first?.language, "en")
        XCTAssertEqual(first.subtitles.first?.label, "English")
        XCTAssertFalse(first.allowsDownload)
        guard case .direct(let url) = first.source else {
            return XCTFail("Expected a direct Stream")
        }
        XCTAssertEqual(url.absoluteString, "https://video.blender.org/object-storage/web_videos/sprite-804.mp4")
        XCTAssertEqual(StreamRowText.qualityLabel(first), "1080p")
        XCTAssertEqual(StreamRowText.sizeLabel(first.sizeBytes), "105 MB")

        // Normal ranking puts the higher resolution first.
        let ranked = StreamRanker(networkGuard: P2PNetworkGuard(snapshotProvider: { P2PNetworkSnapshot() }))
            .rank(candidates: streams, settings: AppSettings())
        XCTAssertEqual(ranked.first?.stream.quality, "1080p")
    }

    // MARK: - Fallback and remembering

    @MainActor
    func testFallsBackToBundledCopyAndRemembersTheSiteAnswer() async throws {
        let film = try XCTUnwrap(BlenderStudioCatalog.film(id: "sintel"))
        let bundledList = try fixtureVideoList()
        let bundled = [film.fileKey: bundledList]

        MockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let failing = BlenderStudioSource(
            session: MockURLProtocol.makeSession(),
            baseURL: URL(string: "https://video.blender.org/api/v1/videos/")!,
            bundled: bundled,
            timeout: 0.2
        )
        let fallback = await failing.fileList(for: film)
        XCTAssertEqual(fallback, bundledList)
        XCTAssertEqual(MockURLProtocol.requests.map(\.path), ["/api/v1/videos/\(film.uuid!)"])
        XCTAssertTrue(MockURLProtocol.requests.allSatisfy { $0.method == "GET" })

        // Now the site answers; the answer is remembered and not asked again.
        MockURLProtocol.reset()
        let videoData = try fixtureData("peerTube-video")
        let captionData = try fixtureData("peerTube-captions")
        MockURLProtocol.setHandler { request in
            if request.path.hasSuffix("/captions") {
                return .json(String(decoding: captionData, as: UTF8.self))
            }
            return .json(String(decoding: videoData, as: UTF8.self))
        }
        let source = BlenderStudioSource(
            session: MockURLProtocol.makeSession(),
            baseURL: URL(string: "https://video.blender.org/api/v1/videos/")!,
            bundled: bundled,
            timeout: 1
        )
        let first = await source.fileList(for: film)
        let second = await source.fileList(for: film)
        XCTAssertEqual(first?.downloadEnabled, false)
        XCTAssertEqual(first?.files.count, 2)
        XCTAssertEqual(first?.captions.count, 4)
        XCTAssertEqual(second, first)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)
    }

    @MainActor
    func testAnEmptyAnswerFromTheSiteNeverReplacesTheBundledFiles() async throws {
        let film = try XCTUnwrap(BlenderStudioCatalog.film(id: "sintel"))
        let bundledList = try fixtureVideoList()
        MockURLProtocol.setHandler { _ in .json("{\"files\":[],\"streamingPlaylists\":[]}") }
        let source = BlenderStudioSource(
            session: MockURLProtocol.makeSession(),
            bundled: [film.fileKey: bundledList],
            timeout: 1
        )
        let list = await source.fileList(for: film)
        XCTAssertEqual(list, bundledList)
        XCTAssertNil(source.cache.list(for: film.fileKey))
    }

    // MARK: - Where they show up

    func testSearchMatchesTitleWordsOnly() {
        func names(_ query: String) -> [String] { BlenderStudioCatalog.search(query).map(\.name) }
        XCTAssertEqual(names("st"), ["Tears of Steel"])
        XCTAssertEqual(names("comedy"), [])
        XCTAssertEqual(names("big bun"), ["Big Buck Bunny"])
        XCTAssertEqual(names("wing it"), ["Wing It!"])
        XCTAssertEqual(names("caminandes").count, 3)
        XCTAssertEqual(names("Blender").count, 18)
        XCTAssertEqual(names("  "), [])
    }

    func testBuiltInFilmsDoNotPushAheadInSearch() throws {
        let found = (1...6).map { Title(tmdbID: 9000 + $0, name: "Spring \($0)", kind: .movie) }
        let spring = BlenderStudioCatalog.search("spring")
        XCTAssertEqual(BlenderStudioCatalog.merge(spring, into: found, query: "spring").first?.name, "Spring")
        XCTAssertEqual(BlenderStudioCatalog.merge(spring, into: found, query: "spr")[4].name, "Spring")

        let sameName = [Title(tmdbID: 9100, name: "Hero", kind: .movie)] + found
        let hero = BlenderStudioCatalog.search("hero")
        XCTAssertEqual(
            BlenderStudioCatalog.merge(hero, into: sameName, query: "hero").prefix(2).map(\.name),
            ["Hero", "HERO"]
        )
    }

    func testHomeOffersOneFilmEveryThirdDayAndNeverFirst() {
        let found = (1...8).map { Title(tmdbID: 9000 + $0, name: "Film \($0)", kind: .movie) }
        func builtInPlaces(day: Int) -> [Int] {
            BlenderStudioCatalog.mixed(into: found, finishedTitleIDs: [], day: day)
                .enumerated().filter { BlenderStudioCatalog.isBuiltIn($0.element) }.map(\.offset)
        }
        XCTAssertEqual(builtInPlaces(day: 3).prefix(2), [2, 9])
        XCTAssertEqual(builtInPlaces(day: 4).first, 8)
    }

    func testBuiltInFilmsFillTheRowWhenThereIsNothingElse() {
        let titles = BlenderStudioCatalog.mixed(into: [], finishedTitleIDs: [], day: 0)
        let plan = TonightThreePlanner.plan(
            TonightThreeInput(recommendations: [], discovery: titles, now: Date())
        )
        XCTAssertEqual(plan.initial.count, 3)
        var deck = TonightThreeDeck(plan: plan)
        XCTAssertTrue(deck.showThreeOthers())
        XCTAssertEqual(deck.current.count, 3)
    }

    // MARK: - Switch off

    func testSwitchIsStoredForEveryoneAndOffHidesFilms() throws {
        let oldJSON = """
        {"tmdbAPIKey":"k","tmdbBaseURL":"https://api.themoviedb.org/3","streamCacheLimitGB":30,"vpnOnlyP2P":false,"wifiOnlyP2P":false,"backgroundDownloadKeepAlive":true}
        """
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(oldJSON.utf8))
        XCTAssertTrue(old.blenderStudioEnabled)
        var off = old
        off.blenderStudioEnabled = false
        let roundTrip = try JSONDecoder().decode(
            AppSettings.self,
            from: try JSONEncoder().encode(off)
        )
        XCTAssertFalse(roundTrip.blenderStudioEnabled)

        XCTAssertEqual(BlenderStudioCatalog.search("sintel").map(\.name), ["Sintel"])
        XCTAssertTrue(BlenderStudioCatalog.search("sintel", enabled: false).isEmpty)
        XCTAssertTrue(BlenderStudioCatalog.titles(enabled: false).isEmpty)
        XCTAssertEqual(BlenderStudioCatalog.titles(enabled: true).count, 18)
    }

    @MainActor
    func testAggregatorIncludesBlenderStreamsOnlyWhenOn() async throws {
        let storeDirectory = try makeDirectory("blender-store")
        let manager = try await TorrentTestSupport.makeProfileManager(baseDirectory: storeDirectory)
        let film = try XCTUnwrap(BlenderStudioCatalog.film(id: "sprite-fright"))
        let title = BlenderStudioCatalog.title(for: film)
        let bundled = [film.fileKey: try fixtureVideoList()]
        MockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let source = BlenderStudioSource(
            session: MockURLProtocol.makeSession(),
            baseURL: URL(string: "https://video.blender.org/api/v1/videos/")!,
            bundled: bundled,
            timeout: 0.2
        )

        let enabledAggregator = StreamAggregator(
            profileManager: manager,
            perSourceTimeout: 1,
            blenderStudio: source,
            blenderEnabled: { true }
        )
        let enabledBatches = await Self.collect(enabledAggregator.streams(for: title, episode: nil))
        let studioBatch = try XCTUnwrap(enabledBatches.first { $0.source == .studio })
        XCTAssertEqual(studioBatch.sourceName, "Blender Studio")
        XCTAssertEqual(studioBatch.outcome, .loaded(count: 2))
        XCTAssertEqual(studioBatch.streams.count, 2)

        let disabledAggregator = StreamAggregator(
            profileManager: manager,
            perSourceTimeout: 1,
            blenderStudio: source,
            blenderEnabled: { false }
        )
        let disabledBatches = await Self.collect(disabledAggregator.streams(for: title, episode: nil))
        XCTAssertFalse(disabledBatches.contains { $0.source == .studio })
        XCTAssertFalse(disabledBatches.flatMap(\.streams).contains { $0.providerID == BlenderStudioSource.providerID })
    }

    private static func collect(_ stream: AsyncStream<StreamBatch>) async -> [StreamBatch] {
        var batches: [StreamBatch] = []
        for await batch in stream {
            batches.append(batch)
            if batch.isFinal { break }
        }
        return batches
    }

    // MARK: - Search without a key or internet

    @MainActor
    func testSearchFindsBuiltInFilmsWithoutKeyOrInternet() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "" },
            tmdbSearch: { _ in [] },
            cinemetaSearch: { _ in throw URLError(.notConnectedToInternet) },
            debounceDelay: 0,
            cinemetaDelay: 0,
            localSearch: { BlenderStudioCatalog.search($0) }
        )
        loader.submit("sintel")
        await waitUntilFinished(loader)
        XCTAssertEqual(loader.results.map(\.name), ["Sintel"])
        XCTAssertNil(loader.errorMessage)
        XCTAssertTrue(loader.hasCompleted)
    }

    @MainActor
    func testSearchMergesBuiltInFilmsWithRemoteAndSkipsDuplicates() async {
        let sintelRemote = Title(tmdbID: 45745, externalIDs: ExternalIDs(imdbID: "tt1727587"), name: "Sintel", kind: .movie)
        let other = Title(tmdbID: 999_999, name: "A Remote Film", kind: .movie)
        let loader = SearchLoader(
            tmdbKeyProvider: { "" },
            tmdbSearch: { _ in [] },
            cinemetaSearch: { _ in [sintelRemote, other] },
            debounceDelay: 0,
            cinemetaDelay: 0,
            localSearch: { BlenderStudioCatalog.search($0) }
        )
        loader.submit("sintel")
        await waitUntilFinished(loader)
        XCTAssertEqual(loader.results.filter { $0.name == "Sintel" }.count, 1)
        XCTAssertTrue(loader.results.contains { $0.name == "A Remote Film" })
        XCTAssertNotNil(loader.results.first { $0.name == "Sintel" }?.posterPath)
    }

    @MainActor
    private func waitUntilFinished(_ loader: SearchLoader) async {
        for _ in 0..<200 where loader.isSearching || !loader.hasCompleted {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Film page details from the catalog

    @MainActor
    func testFilmPageOpensFromCatalogWhenTMDBCannotBeAsked() async throws {
        let film = try XCTUnwrap(BlenderStudioCatalog.film(id: "sintel"))
        let details = BlenderStudioCatalog.details(for: film)
        XCTAssertEqual(details.title.overview, film.overview)
        XCTAssertEqual(details.title.runtimeMinutes, film.minutes)

        let loader = TitleDetailLoader(
            title: BlenderStudioCatalog.title(for: film),
            tmdbKeyProvider: { "" },
            tmdbDetails: { _, _ in throw URLError(.notConnectedToInternet) },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in throw URLError(.notConnectedToInternet) },
            cinemetaDetailsMatching: { _ in throw URLError(.notConnectedToInternet) },
            hedgeDelay: 0,
            catalogDetails: { details }
        )
        await loader.loadIfNeeded()
        XCTAssertEqual(loader.details, details)
        XCTAssertNil(loader.detailsError)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertFalse(loader.usingCinemetaFallback)
    }

    @MainActor
    func testFilmPageKeepsCatalogWhenKeyIsSetButTMDBFails() async throws {
        let film = try XCTUnwrap(BlenderStudioCatalog.film(id: "sintel"))
        let details = BlenderStudioCatalog.details(for: film)
        let loader = TitleDetailLoader(
            title: BlenderStudioCatalog.title(for: film),
            tmdbKeyProvider: { "some-key" },
            tmdbDetails: { _, _ in throw URLError(.timedOut) },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in throw URLError(.timedOut) },
            cinemetaDetailsMatching: { _ in throw URLError(.timedOut) },
            hedgeDelay: 0,
            catalogDetails: { details }
        )
        await loader.loadIfNeeded()
        XCTAssertEqual(loader.details, details)
        XCTAssertNil(loader.detailsError)
    }

    // MARK: - At most one of three

    func testPlayableNowKeepsAtMostOneBlenderFilm() throws {
        let sintel = try XCTUnwrap(BlenderStudioCatalog.film(id: "sintel"))
        let spring = try XCTUnwrap(BlenderStudioCatalog.film(id: "spring"))
        let charge = try XCTUnwrap(BlenderStudioCatalog.film(id: "charge"))
        let regularA = Title(tmdbID: 501, name: "Regular A")
        let regularB = Title(tmdbID: 502, name: "Regular B")
        let regularC = Title(tmdbID: 503, name: "Regular C")

        let plan = PlayableNowPlanner.plan(
            downloads: [BlenderStudioCatalog.title(for: sintel), BlenderStudioCatalog.title(for: spring), regularA],
            available: [
                PlayableNowCandidate(title: BlenderStudioCatalog.title(for: charge), streamCount: 3),
                PlayableNowCandidate(title: regularB, streamCount: 2),
                PlayableNowCandidate(title: regularC, streamCount: 1)
            ],
            excludingTitleID: "tmdb:1"
        )
        XCTAssertEqual(plan.count, 3)
        XCTAssertEqual(plan.filter { BlenderStudioCatalog.isBuiltIn($0.title) }.count, 1)
        XCTAssertEqual(plan.map(\.title.id), [
            BlenderStudioCatalog.title(for: sintel).id, regularA.id, regularB.id
        ])
    }

    func testThreeForTonightKeepsAtMostOneBlenderFilm() throws {
        let sintel = BlenderStudioCatalog.title(for: try XCTUnwrap(BlenderStudioCatalog.film(id: "sintel")))
        let spring = BlenderStudioCatalog.title(for: try XCTUnwrap(BlenderStudioCatalog.film(id: "spring")))
        let charge = BlenderStudioCatalog.title(for: try XCTUnwrap(BlenderStudioCatalog.film(id: "charge")))
        let other1 = Title(tmdbID: 701, name: "Other One")
        let other2 = Title(tmdbID: 702, name: "Other Two")

        let input = TonightThreeInput(
            recommendations: [sintel, spring, charge, other1, other2].map { ranked($0) },
            discovery: [],
            now: Date()
        )
        let plan = TonightThreePlanner.plan(input)
        XCTAssertEqual(plan.initial.count, 3)
        XCTAssertEqual(plan.initial.filter { BlenderStudioCatalog.isBuiltIn($0.title) }.count, 1)
        XCTAssertTrue(plan.others.contains { BlenderStudioCatalog.isBuiltIn($0.title) })

        var deck = TonightThreeDeck(plan: plan)
        XCTAssertTrue(deck.showThreeOthers())
        // Only the two skipped films are left, so they may share the row.
        XCTAssertEqual(deck.current.map(\.title.id), [spring.id, charge.id])
    }

    private func ranked(_ title: Title) -> RankedTitle {
        let identity = TitleIdentity(title: title)
        return RankedTitle(
            identity: identity,
            title: title,
            features: TitleTasteFeatures.base(from: title),
            score: 1,
            featureSimilarity: 0.8,
            negativePenalty: 0,
            seedAffinity: 0.5,
            ratingQuality: 0.5,
            recency: 0.5,
            reason: .becauseYouLiked(seedName: "Sprite Fright")
        )
    }

    // MARK: - Download all

    func testDownloadPlanPicks1080pWhereThereIsOneAndSkipsPlayOnly() throws {
        let lists = try BlenderStudioBundled.decode(try fixtureData("studio-files"))
        let films = [
            filmForDownload(id: "full", key: "film-full"),
            filmForDownload(id: "small", key: "film-720"),
            filmForDownload(id: "play-only", key: "film-play-only")
        ]
        // The fixture uses its own keys, so map the catalogue films to them.
        var mapped: [String: BlenderStudioFileList] = [:]
        mapped[films[0].fileKey] = lists["film-full"]
        mapped[films[1].fileKey] = lists["film-720"]
        mapped[films[2].fileKey] = lists["film-play-only"]

        let plan = BlenderStudioDownloads.plan(films: films, files: mapped)
        XCTAssertEqual(plan.map(\.film.id), ["full", "small"])
        XCTAssertEqual(plan.map(\.file.label), ["1080p", "720p"])
        XCTAssertEqual(BlenderStudioDownloads.totalBytes(plan), 100_635_721 + 117_134_159)
        XCTAssertEqual(BlenderStudioDownloads.sizeText(100_635_721 + 117_134_159), "208 MB")

        let noRoom = BlenderStudioDownloadCopy.prompt(
            count: plan.count,
            totalBytes: BlenderStudioDownloads.totalBytes(plan),
            freeBytes: 100_000_000
        )
        XCTAssertNil(noRoom.confirmTitle)
        XCTAssertEqual(noRoom.title, "Not enough space")
        XCTAssertTrue(noRoom.message.contains("208 MB"))

        let roomy = BlenderStudioDownloadCopy.prompt(
            count: plan.count,
            totalBytes: BlenderStudioDownloads.totalBytes(plan),
            freeBytes: 5_000_000_000
        )
        XCTAssertEqual(roomy.confirmTitle, "Download")
        XCTAssertEqual(roomy.title, "Download 2 films?")
        XCTAssertTrue(roomy.message.contains("208 MB"))

        let rest = BlenderStudioDownloads.plan(
            films: films,
            files: mapped,
            downloadedTitleIDs: [BlenderStudioCatalog.title(for: films[0]).id]
        )
        XCTAssertFalse(rest.contains { $0.film.id == "full" })
    }

    private func filmForDownload(id: String, key: String) -> BlenderStudioFilm {
        BlenderStudioFilm(
            id: id,
            title: id,
            year: 2020,
            minutes: 3,
            overview: "",
            tmdbID: 0,
            imdbID: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: "2020-01-01",
            genres: [],
            uuid: key,
            licence: "CC BY",
            credit: BlenderStudioCatalog.attribution,
            seriesID: nil,
            episodeNumber: nil
        )
    }

    func testCatalogDownloadAllIsTheReal1080pSum() throws {
        let bundled = BlenderStudioBundled.load()
        let plan = BlenderStudioDownloads.plan(files: bundled)
        XCTAssertEqual(plan.count, 17)
        XCTAssertFalse(plan.contains { $0.film.id == "singularity" })
        XCTAssertTrue(plan.contains { $0.film.id == "caminandes-1" })
        XCTAssertTrue(plan.allSatisfy { $0.stream.allowsDownload })
        XCTAssertTrue(plan.allSatisfy { $0.file.label == "1080p" || $0.film.id == "elephants-dream" || $0.film.id == "hero" })
        XCTAssertEqual(plan.first { $0.film.id == "charge" }?.file.label, "1080p")
        XCTAssertEqual(plan.first { $0.film.id == "elephants-dream" }?.file.label, "720p")
        XCTAssertEqual(BlenderStudioDownloads.totalBytes(plan), 1_933_740_632)
        XCTAssertEqual(BlenderStudioDownloads.sizeText(BlenderStudioDownloads.totalBytes(plan)), "1.8 GB")
    }

    // MARK: - Play one for me

    func testPlayOneForMePicksAnUnfinishedFilm() throws {
        let films = BlenderStudioCatalog.films
        let sintel = try XCTUnwrap(films.first { $0.id == "sintel" })
        let finished: Set<String> = [BlenderStudioCatalog.title(for: sintel).id]
        let picked = BlenderStudioPlayOne.pick(
            films: films,
            finishedTitleIDs: finished,
            randomIndex: { _ in 0 }
        )
        XCTAssertEqual(picked?.id, films.first?.id)
        XCTAssertNotEqual(picked?.id, sintel.id)

        let onlyTwo = [sintel, try XCTUnwrap(films.first { $0.id == "spring" })]
        let second = BlenderStudioPlayOne.pick(
            films: onlyTwo,
            finishedTitleIDs: [BlenderStudioCatalog.title(for: sintel).id],
            randomIndex: { _ in 5 }
        )
        XCTAssertEqual(second?.id, "spring")

        let allFinished = Set(films.map { BlenderStudioCatalog.title(for: $0).id })
        let fallback = BlenderStudioPlayOne.pick(
            films: onlyTwo,
            finishedTitleIDs: allFinished,
            randomIndex: { _ in 0 }
        )
        XCTAssertEqual(fallback?.id, sintel.id)
        XCTAssertNotNil(BlenderStudioPlayOne.randomFilm(finishedTitleIDs: []))
    }
}

private extension URL {
    func asData() -> Data? {
        try? Data(contentsOf: self)
    }
}
