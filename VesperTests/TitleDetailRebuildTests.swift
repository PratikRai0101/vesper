import XCTest
@testable import Vesper

@MainActor
final class TitleDetailRebuildTests: XCTestCase {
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

    private func directStream(
        id: String,
        quality: String,
        size: Int64? = nil,
        subtitles: [StreamSubtitle] = []
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: "\(quality) Direct",
            source: .direct(url: URL(string: "https://cdn.example.com/\(id).mp4")!),
            providerKind: .addon,
            providerID: "addon.test",
            quality: quality,
            sizeBytes: size,
            subtitles: subtitles
        )
    }

    private func rank(_ streams: [Vesper.Stream], vpnActive: Bool = true) -> [RankedStream] {
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isWiFi: true, isVPNActive: vpnActive)
        })
        return StreamRanker(networkGuard: guardInstance).rank(
            candidates: streams,
            settings: AppSettings()
        )
    }

    // MARK: - Hero copy

    func testPrimaryButtonNamesPlayAndResumeEpisode() {
        let series = Title(tmdbID: 10, name: "Caminandes", kind: .series)
        let episode = Episode(titleID: series.id, seasonNumber: 1, episodeNumber: 3, name: "Llamigos")
        XCTAssertEqual(
            TitleDetailCopy.primaryButtonTitle(
                title: series,
                episode: episode,
                movieHasProgress: false,
                episodeProgress: nil
            ),
            "Play Episode 3"
        )
        let inProgress = WatchProgress(
            profileID: UUID(),
            target: .episode(titleID: series.id, seasonNumber: 1, episodeNumber: 3),
            positionSeconds: 30,
            durationSeconds: 120
        )
        XCTAssertEqual(
            TitleDetailCopy.primaryButtonTitle(
                title: series,
                episode: episode,
                movieHasProgress: false,
                episodeProgress: inProgress
            ),
            "Resume Episode 3"
        )

        let film = Title(tmdbID: 11, name: "Cosmos Laundromat")
        XCTAssertEqual(
            TitleDetailCopy.primaryButtonTitle(
                title: film,
                episode: nil,
                movieHasProgress: false,
                episodeProgress: nil
            ),
            "Play"
        )
        XCTAssertEqual(
            TitleDetailCopy.primaryButtonTitle(
                title: film,
                episode: nil,
                movieHasProgress: true,
                episodeProgress: nil
            ),
            "Resume"
        )
    }

    func testFactsLineForFilmAndSeriesUsesRealStreamQuality() {
        let film = Title(
            tmdbID: 12,
            name: "Cosmos Laundromat",
            kind: .movie,
            releaseDate: "2015-06-24",
            genres: ["Fantasy"],
            runtimeMinutes: 12
        )
        let stream = directStream(id: "4k", quality: "2160p")
        let summary = TitlePlaybackSummary(
            stream: rank([stream])[0],
            isRemembered: false,
            statusText: "Plays in 4K, direct",
            canPlay: true,
            isWaiting: false
        )
        XCTAssertEqual(
            TitleDetailCopy.factsLine(title: film, details: nil, summary: summary, episodeCount: 0),
            "Fantasy · 2015 · 12 min · 4K"
        )

        let series = Title(
            tmdbID: 13,
            name: "Caminandes",
            kind: .series,
            releaseDate: "2013-01-01",
            genres: ["Comedy"]
        )
        let details = TitleDetails(
            title: series,
            seasons: [SeasonSummary(seasonNumber: 1, name: "Season 1", episodeCount: 3)],
            lastAirDate: "2016-05-01"
        )
        let hdSummary = TitlePlaybackSummary(
            stream: rank([directStream(id: "hd", quality: "1080p")])[0],
            isRemembered: false,
            statusText: "Plays in 1080p, direct",
            canPlay: true,
            isWaiting: false
        )
        XCTAssertEqual(
            TitleDetailCopy.factsLine(
                title: series,
                details: details,
                summary: hdSummary,
                episodeCount: 3
            ),
            "Comedy · 2013–2016 · 3 episodes · 1080p"
        )

        let waiting = TitlePlaybackSummary(
            stream: nil,
            isRemembered: false,
            statusText: "Still checking sources…",
            canPlay: false,
            isWaiting: true
        )
        XCTAssertEqual(
            TitleDetailCopy.factsLine(title: film, details: nil, summary: waiting, episodeCount: 0),
            "Fantasy · 2015 · 12 min"
        )
    }

    // MARK: - Who made it / Good to know / More from

    func testWhoMadeItShowsOnlyRealData() {
        let film = Title(tmdbID: 1, name: "Film")
        let details = TitleDetails(
            title: film,
            cast: [
                CastMember(id: 1, name: "Pierre Bokma", character: "Franck", order: 0),
                CastMember(id: 2, name: "Reinout Scholten van Aschat", character: "Victor", order: 1)
            ],
            directors: [CreditPerson(id: 10, name: "Mathieu Auvray")],
            writers: [CreditPerson(id: 11, name: "Esther Wouda")]
        )
        let rows = TitleDetailCopy.whoMadeItRows(details: details)
        XCTAssertEqual(rows.map(\.label), ["Director", "Writer", "Franck", "Victor"])
        XCTAssertEqual(rows.map(\.value), [
            "Mathieu Auvray", "Esther Wouda", "Pierre Bokma", "Reinout Scholten van Aschat"
        ])

        let namesOnly = TitleDetails(
            title: film,
            cast: [CastMember(id: 1, name: "Pierre Bokma")]
        )
        XCTAssertEqual(
            TitleDetailCopy.whoMadeItRows(details: namesOnly),
            [TitleFactRow(label: "Cast", value: "Pierre Bokma")]
        )
        XCTAssertTrue(TitleDetailCopy.whoMadeItRows(details: nil).isEmpty)
        XCTAssertTrue(TitleDetailCopy.whoMadeItRows(details: TitleDetails(title: film)).isEmpty)
    }

    func testGoodToKnowUsesCountryLanguageSubtitlesAndSmallestFoundStream() {
        let film = Title(tmdbID: 1, name: "Film", releaseDate: "2015-06-24")
        let details = TitleDetails(
            title: film,
            countries: ["Netherlands"],
            languages: ["English"]
        )
        let subtitles: [StreamSubtitle] = [
            StreamSubtitle(url: URL(string: "https://subs.example.com/en.vtt")!, language: "en"),
            StreamSubtitle(url: URL(string: "https://subs.example.com/fr.vtt")!, language: "fr"),
            StreamSubtitle(url: URL(string: "https://subs.example.com/en2.vtt")!, language: "eng")
        ]
        let streams = rank([
            directStream(id: "hd", quality: "1080p", size: 96 * 1_048_576, subtitles: subtitles),
            directStream(id: "small", quality: "720p", size: 41 * 1_048_576, subtitles: subtitles)
        ])
        let rows = TitleDetailCopy.goodToKnowRows(title: film, details: details, ranked: streams)
        XCTAssertEqual(rows.map(\.label), ["Released", "Language", "Subtitles", "Smallest version"])
        XCTAssertEqual(rows.map(\.value), ["2015, Netherlands", "English", "English and 1 more", "720p, 41 MB"])

        // No country, language, subtitles or sizes: only the real year remains.
        let bare = TitleDetailCopy.goodToKnowRows(title: film, details: nil, ranked: [])
        XCTAssertEqual(bare, [TitleFactRow(label: "Released", value: "2015")])
        XCTAssertEqual(TitleDetailCopy.languageName("eng"), "English")
        XCTAssertEqual(TitleDetailCopy.languageName("English"), "English")
        XCTAssertEqual(TitleDetailCopy.languageName("und"), "")
    }

    func testMoreFromPrefersCollectionThenCompanyThenDirector() {
        let film = Title(tmdbID: 1, name: "Cosmos Laundromat", genres: ["Fantasy"], runtimeMinutes: 12)
        let collectionDetails = TitleDetails(
            title: film,
            directors: [CreditPerson(id: 10, name: "Mathieu Auvray")],
            collection: TitleCollection(id: 900, name: "Blender Collection"),
            productionCompanies: [CreditPerson(id: 7, name: "Blender Studio")]
        )
        XCTAssertEqual(
            TitleDetailCopy.moreFromTarget(title: film, details: collectionDetails)?.source,
            .collection(id: 900, name: "Blender Collection")
        )
        XCTAssertEqual(
            TitleDetailCopy.moreFromTarget(title: film, details: collectionDetails)?.name,
            "Blender Collection"
        )

        let companyDetails = TitleDetails(
            title: film,
            directors: [CreditPerson(id: 10, name: "Mathieu Auvray")],
            productionCompanies: [CreditPerson(id: 7, name: "Blender Studio")]
        )
        XCTAssertEqual(
            TitleDetailCopy.moreFromTarget(title: film, details: companyDetails)?.source,
            .company(kind: .movie, id: 7, name: "Blender Studio")
        )

        let directorDetails = TitleDetails(
            title: film,
            directors: [CreditPerson(id: 10, name: "Mathieu Auvray")]
        )
        XCTAssertEqual(
            TitleDetailCopy.moreFromTarget(title: film, details: directorDetails)?.source,
            .person(kind: .movie, id: 10, name: "Mathieu Auvray")
        )

        let namedDirector = TitleDetails(
            title: film,
            directors: [CreditPerson(name: "Mathieu Auvray")]
        )
        XCTAssertEqual(
            TitleDetailCopy.moreFromTarget(title: film, details: namedDirector)?.source,
            .personName(kind: .movie, name: "Mathieu Auvray")
        )
        XCTAssertNil(TitleDetailCopy.moreFromTarget(title: film, details: TitleDetails(title: film)))
        XCTAssertEqual(TitleDetailCopy.shelfSubtitle(for: film), "Fantasy · 12 min")
    }

    // MARK: - Marking one Episode

    func testMarkingOneEpisodeDoesNotMarkTheWholeSeries() async throws {
        let directory = try makeDirectory("episode-marking")
        let manager = try await TorrentTestSupport.makeProfileManager(baseDirectory: directory)
        let series = Title(tmdbID: 50, name: "Caminandes", kind: .series)
        let episode1 = Episode(titleID: series.id, seasonNumber: 1, episodeNumber: 1, name: "Llama Drama", runtimeMinutes: 2)
        let episode2 = Episode(titleID: series.id, seasonNumber: 1, episodeNumber: 2, name: "Gran Dillama", runtimeMinutes: 2)
        let episode3 = Episode(titleID: series.id, seasonNumber: 1, episodeNumber: 3, name: "Llamigos", runtimeMinutes: 2)

        try await EpisodeWatchActions.markWatched(episode: episode1, title: series, in: manager)
        try await EpisodeWatchActions.markWatched(episode: episode2, title: series, in: manager)

        let progress = manager.watchProgress
        XCTAssertEqual(progress.count, 2)
        let targets = Set(progress.map(\.target))
        XCTAssertEqual(targets, [
            WatchTarget.episode(titleID: series.id, seasonNumber: 1, episodeNumber: 1),
            WatchTarget.episode(titleID: series.id, seasonNumber: 1, episodeNumber: 2)
        ])
        XCTAssertTrue(progress.allSatisfy(\.isCompleted))
        XCTAssertFalse(targets.contains(.title(titleID: series.id)))
        XCTAssertFalse(targets.contains(
            .episode(titleID: series.id, seasonNumber: 1, episodeNumber: 3)
        ))

        try await EpisodeWatchActions.markUnwatched(episode: episode2, title: series, in: manager)
        XCTAssertEqual(manager.watchProgress.map(\.target), [
            WatchTarget.episode(titleID: series.id, seasonNumber: 1, episodeNumber: 1)
        ])
        XCTAssertFalse(manager.watchProgress.contains {
            $0.target == EpisodeWatchActions.target(titleID: series.id, episode: episode3)
        })
    }

    // MARK: - Live Stream loader

    func testTitleStreamsLoaderReportsSourcesStillAnswering() async throws {
        let store = LocalStore(baseDirectory: try makeDirectory("live-streams-store"))
        let fast = Addon(
            id: "addon.fast",
            name: "Fast Source",
            manifestURL: URL(string: "https://fast.example.com/manifest.json")!,
            resources: ["stream"],
            types: ["movie"],
            isEnabled: true
        )
        let slow = Addon(
            id: "addon.slow",
            name: "Slow Source",
            manifestURL: URL(string: "https://slow.example.com/manifest.json")!,
            resources: ["stream"],
            types: ["movie"],
            isEnabled: true
        )
        MockURLProtocol.setHandler { request in
            let body = """
            {"streams":[{"name":"Direct","title":"1080p","url":"https://cdn.example.com/\(request.url.host ?? "x").mp4"}]}
            """
            if (request.url.host ?? "").contains("slow") {
                return MockURLProtocol.Stub.json(body, delay: 1.2)
            }
            return MockURLProtocol.Stub.json(body)
        }
        let container = AppContainer(
            localStore: store,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: false),
            p2pGuard: P2PNetworkGuard(snapshotProvider: {
                P2PNetworkSnapshot(isConnected: true, isWiFi: true, isVPNActive: true)
            }),
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession(), perAddonTimeout: 3),
            downloadsDirectory: try makeDirectory("live-streams-downloads"),
            cacheDirectory: try makeDirectory("live-streams-cache")
        )
        await container.bootstrap()
        try await container.profileManager.upsertAddon(fast)
        try await container.profileManager.upsertAddon(slow)
        let title = Title(tmdbID: 5, externalIDs: ExternalIDs(imdbID: "tt0000005"), name: "Live")
        let loader = TitleStreamsLoader(container: container, title: title, episode: nil)
        loader.startIfNeeded()
        let deadline = Date().addingTimeInterval(3)
        while loader.ranked.isEmpty && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(loader.ranked.count, 1)
        XCTAssertFalse(loader.isFinished)
        XCTAssertEqual(loader.pendingSourceCount, 1)
        XCTAssertEqual(StreamEmptyCopy.pendingLabel(loader.pendingSourceCount), "Still checking 1 source")

        while !loader.isFinished && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(loader.isFinished)
        XCTAssertEqual(loader.pendingSourceCount, 0)
        XCTAssertEqual(loader.ranked.count, 2)
        XCTAssertEqual(Set(loader.statuses.map(\.name)), ["Fast Source", "Slow Source"])
    }

    func testTitleStreamsLoaderShowsLiveSourcesThenFinishes() async throws {
        let directory = try makeDirectory("streams-loader")
        let addon = Addon(
            id: "addon.one",
            name: "Living Room",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
            resources: ["stream"],
            types: ["movie"],
            isEnabled: true
        )
        MockURLProtocol.setHandler { request in
            if request.url.path.hasSuffix("/stream/movie/tt0133093.json") {
                return MockURLProtocol.Stub.json("""
                {"streams":[
                  {"name":"Direct","title":"1080p H.264 5.1 sound","url":"https://cdn.example.com/hd.mp4","behaviorHints":{"videoSize":100663296}},
                  {"name":"Direct","title":"720p H.264 stereo","url":"https://cdn.example.com/sd.mp4","behaviorHints":{"videoSize":42991616}}
                ]}
                """)
            }
            return MockURLProtocol.Stub.json("{}", status: 404)
        }
        let store = LocalStore(baseDirectory: try makeDirectory("streams-store"))
        let container = AppContainer(
            localStore: store,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: false),
            p2pGuard: P2PNetworkGuard(snapshotProvider: {
                P2PNetworkSnapshot(isConnected: true, isWiFi: true, isVPNActive: true)
            }),
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession(), perAddonTimeout: 2),
            downloadsDirectory: try makeDirectory("streams-downloads"),
            cacheDirectory: try makeDirectory("streams-cache")
        )
        await container.bootstrap()
        try await container.profileManager.upsertAddon(addon)
        let title = Title(tmdbID: 603, externalIDs: ExternalIDs(imdbID: "tt0133093"), name: "The Matrix")
        let loader = TitleStreamsLoader(container: container, title: title, episode: nil)
        loader.startIfNeeded()
        XCTAssertEqual(loader.expectedSourceIDs, ["addon:addon.one"])
        let deadline = Date().addingTimeInterval(3)
        while !loader.isFinished && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(loader.isFinished)
        XCTAssertEqual(loader.pendingSourceCount, 0)
        XCTAssertEqual(loader.statuses.count, 1)
        XCTAssertEqual(loader.statuses.first?.name, "Living Room")
        XCTAssertEqual(loader.statuses.first?.outcome, .loaded(2))
        XCTAssertEqual(loader.ranked.count, 2)
        XCTAssertEqual(TitleDetailCopy.smallestVersion(ranked: loader.ranked), "720p, 41 MB")
    }
}
