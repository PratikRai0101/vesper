import XCTest
@testable import Vesper

@MainActor
final class HomeFeedLoaderTests: XCTestCase {
    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value

        init(_ value: Value) {
            self.stored = value
        }

        var value: Value {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func set(_ newValue: Value) {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }

    private final class MutableDate: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Date

        init(_ date: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.stored = date
        }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func advance(_ interval: TimeInterval) {
            lock.lock()
            stored = stored.addingTimeInterval(interval)
            lock.unlock()
        }
    }

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    private let cinemetaHost = "v3-cinemeta.strem.io"

    private func waitUntil(
        timeout: TimeInterval = 3.0,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func expectEventually(
        timeout: TimeInterval = 3.0,
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let satisfied = await waitUntil(timeout: timeout, condition)
        XCTAssertTrue(satisfied, file: file, line: line)
    }

    private func makeTMDB(
        apiKey: String = "test-key",
        cache: TMDBResponseCache = TMDBResponseCache(diskDirectory: nil),
        cacheEnabled: Bool = false,
        hedgeDelay: TimeInterval = 0.2,
        overallTimeout: TimeInterval = 1.2
    ) -> TMDBClient {
        TMDBClient(
            session: MockURLProtocol.makeSession(timeout: 30),
            apiKey: apiKey,
            maxAttempts: 1,
            retryDelay: 0.02,
            requestTimeout: 12,
            responseCache: cache,
            cacheEnabled: cacheEnabled,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout,
            retryAfterCap: 0.2,
            networkPathObserver: nil
        )
    }

    private func makeLoader(
        tmdbKey: String = "test-key",
        cache: TMDBResponseCache = TMDBResponseCache(diskDirectory: nil),
        cacheEnabled: Bool = false,
        cinemetaDelay: TimeInterval = 2.5,
        freshnessWindow: TimeInterval = 6 * 60 * 60,
        hedgeDelay: TimeInterval = 0.2,
        overallTimeout: TimeInterval = 1.2,
        nowProvider: @escaping () -> Date = { Date() },
        pathObserver: NetworkPathObserver? = nil
    ) -> HomeFeedLoader {
        let tmdb = makeTMDB(
            cache: cache,
            cacheEnabled: cacheEnabled,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout
        )
        let cinemeta = CinemetaFallbackClient(session: MockURLProtocol.makeSession(timeout: 30))
        return HomeFeedLoader(
            tmdbClient: tmdb,
            cinemetaClient: cinemeta,
            tmdbKeyProvider: { tmdbKey },
            loadKeyProvider: { "\(tmdbKey)|default" },
            cinemetaDelay: cinemetaDelay,
            freshnessWindow: freshnessWindow,
            nowProvider: nowProvider,
            pathObserver: pathObserver
        )
    }

    private func tmdbList(
        _ kind: TitleKind,
        id: Int,
        name: String,
        delay: TimeInterval = 0
    ) -> MockURLProtocol.Stub {
        let field = kind == .movie ? "title" : "name"
        return .json(
            "{\"results\":[{\"id\":\(id),\"\(field)\":\"\(name)\"}]}",
            delay: delay
        )
    }

    private func cinemetaList(
        _ type: String,
        _ names: [String],
        idPrefix: String = "tt100",
        delay: TimeInterval = 0
    ) -> MockURLProtocol.Stub {
        let metas = names.enumerated().map { index, name in
            "{\"id\":\"\(idPrefix)\(index)\",\"type\":\"\(type)\",\"name\":\"\(name)\",\"poster\":\"https://img.example.com/p\(index).jpg\"}"
        }.joined(separator: ",")
        return .json("{\"metas\":[\(metas)]}", delay: delay)
    }

    private func allShelfTMDBStub(
        for request: MockURLProtocol.CapturedRequest,
        suffix: String = "",
        delay: TimeInterval = 0
    ) -> MockURLProtocol.Stub? {
        switch request.path {
        case "/3/trending/movie/week":
            return tmdbList(.movie, id: 101, name: "Trending Movie\(suffix)", delay: delay)
        case "/3/trending/tv/week":
            return tmdbList(.series, id: 102, name: "Trending Series\(suffix)", delay: delay)
        case "/3/movie/101":
            return .json(
                "{\"id\":101,\"title\":\"Trending Movie\(suffix)\",\"genres\":[{\"id\":1,\"name\":\"Drama\"}],\"external_ids\":{\"imdb_id\":\"tt0101\"}}",
                delay: delay
            )
        case "/3/movie/popular":
            return tmdbList(.movie, id: 201, name: "Popular Movie\(suffix)", delay: delay)
        case "/3/tv/popular":
            return tmdbList(.series, id: 202, name: "Popular Series\(suffix)", delay: delay)
        case "/3/movie/top_rated":
            return tmdbList(.movie, id: 301, name: "Top Rated Movie\(suffix)", delay: delay)
        case "/3/tv/top_rated":
            return tmdbList(.series, id: 302, name: "Top Rated Series\(suffix)", delay: delay)
        case "/3/movie/now_playing":
            return tmdbList(.movie, id: 401, name: "In Cinema Movie\(suffix)", delay: delay)
        case "/3/movie/upcoming":
            return tmdbList(.movie, id: 501, name: "Upcoming Movie\(suffix)", delay: delay)
        case "/3/discover/movie":
            let genre = request.queryValue("with_genres") ?? ""
            let name: String
            switch genre {
            case "28": name = "Action Movie"
            case "35": name = "Comedy Movie"
            case "878": name = "SciFi Movie"
            case "16": name = "Animated Movie"
            default: name = "Genre Movie"
            }
            return tmdbList(.movie, id: 600 + (Int(genre) ?? 0), name: "\(name)\(suffix)", delay: delay)
        default:
            return nil
        }
    }

    // MARK: - Shelf loading

    func testLoadsEagerShelvesThenLazyLoadsRemainingShelvesWithoutDuplicates() async {
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                return .json("{\"metas\":[]}")
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(cinemetaDelay: 5.0)
        await loader.loadIfNeeded()

        XCTAssertFalse(loader.isLoading)
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.lastLoadFailed)
        XCTAssertTrue(loader.isUsingTMDB)
        XCTAssertFalse(loader.isShowingCinemetaFallback)
        XCTAssertEqual(
            loader.shelves.map(\.id),
            ["trending-movies", "trending-series", "popular-movies", "popular-series"]
        )
        XCTAssertEqual(loader.shelfSlots.map(\.id), HomeFeedLoader.definitions.map(\.id))
        XCTAssertEqual(loader.shelfSlots.count, 12)

        let trending = loader.shelves.first { $0.id == "trending-movies" }
        let popular = loader.shelves.first { $0.id == "popular-movies" }
        XCTAssertEqual(trending?.titles.map(\.name), ["Trending Movie"])
        XCTAssertEqual(popular?.titles.map(\.name), ["Popular Movie"])
        XCTAssertNotEqual(
            trending?.titles.map(\.id),
            popular?.titles.map(\.id),
            "Trending and Popular must never show the same movie list"
        )
        XCTAssertEqual(trending?.source, .tmdb)
        XCTAssertEqual(popular?.source, .tmdb)
        XCTAssertEqual(loader.heroTitles.map(\.name), ["Trending Movie"])

        let eagerPaths = Set(MockURLProtocol.requests.map(\.path)).subtracting(["/3/movie/101"])
        XCTAssertEqual(
            eagerPaths,
            [
                "/3/trending/movie/week",
                "/3/trending/tv/week",
                "/3/movie/popular",
                "/3/tv/popular"
            ]
        )
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.path == "/3/movie/top_rated" })

        let lazyIDs = HomeFeedLoader.definitions.dropFirst(HomeFeedLoader.eagerShelfIDs.count).map(\.id)
        for id in lazyIDs {
            loader.loadShelfIfNeeded(id: id)
        }
        await expectEventually { loader.shelves.count == 12 }

        let byID = Dictionary(uniqueKeysWithValues: loader.shelves.map { ($0.id, $0) })
        XCTAssertEqual(byID["top-rated-movies"]?.title, "Top Rated Movies")
        XCTAssertEqual(byID["top-rated-movies"]?.titles.map(\.name), ["Top Rated Movie"])
        XCTAssertEqual(byID["top-rated-series"]?.title, "Top Rated Series")
        XCTAssertEqual(byID["top-rated-series"]?.titles.map(\.name), ["Top Rated Series"])
        XCTAssertEqual(byID["in-cinemas"]?.title, "In Cinemas")
        XCTAssertEqual(byID["in-cinemas"]?.titles.map(\.name), ["In Cinema Movie"])
        XCTAssertEqual(byID["upcoming"]?.title, "Upcoming")
        XCTAssertEqual(byID["upcoming"]?.titles.map(\.name), ["Upcoming Movie"])
        XCTAssertEqual(byID["genre-action"]?.title, "Action Movies")
        XCTAssertEqual(byID["genre-action"]?.titles.map(\.name), ["Action Movie"])
        XCTAssertEqual(byID["genre-comedy"]?.title, "Comedy Movies")
        XCTAssertEqual(byID["genre-comedy"]?.titles.map(\.name), ["Comedy Movie"])
        XCTAssertEqual(byID["genre-scifi"]?.title, "Sci-Fi Movies")
        XCTAssertEqual(byID["genre-scifi"]?.titles.map(\.name), ["SciFi Movie"])
        XCTAssertEqual(byID["genre-animation"]?.title, "Animated Movies")
        XCTAssertEqual(byID["genre-animation"]?.titles.map(\.name), ["Animated Movie"])
        XCTAssertTrue(loader.shelves.allSatisfy { $0.source == .tmdb })

        let allPaths = Set(MockURLProtocol.requests.map(\.path)).subtracting(["/3/movie/101"])
        XCTAssertEqual(
            allPaths,
            [
                "/3/trending/movie/week",
                "/3/trending/tv/week",
                "/3/movie/popular",
                "/3/tv/popular",
                "/3/movie/top_rated",
                "/3/tv/top_rated",
                "/3/movie/now_playing",
                "/3/movie/upcoming",
                "/3/discover/movie"
            ]
        )
        XCTAssertFalse(
            MockURLProtocol.requests.contains { $0.url.host == cinemetaHost },
            "Cinemeta must not be queried once TMDB already answered"
        )
        let discoverGenres = Set(
            MockURLProtocol.requests
                .filter { $0.path == "/3/discover/movie" }
                .compactMap { $0.queryValue("with_genres") }
        )
        XCTAssertEqual(discoverGenres, ["28", "35", "878", "16"])
    }

    func testTrendingFailureKeepsOtherShelvesAndNeverBlanksHome() async {
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                return cinemetaList("movie", ["Cinemeta Fallback"])
            }
            if request.path == "/3/trending/movie/week" {
                return .json("{}", status: 500)
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(cinemetaDelay: 0.3, overallTimeout: 0.6)
        await loader.loadIfNeeded()

        XCTAssertFalse(loader.isLoading)
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.lastLoadFailed)
        XCTAssertFalse(loader.isShowingCinemetaFallback)
        XCTAssertEqual(
            Set(loader.shelves.map(\.id)),
            ["trending-series", "popular-movies", "popular-series"]
        )
        XCTAssertFalse(loader.shelves.contains { $0.id == "trending-movies" })
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.url.host == cinemetaHost })
    }

    func testShelvesAppearIndependentlyWhileOthersAreStillLoading() async {
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                return .json("{\"metas\":[]}")
            }
            if request.path == "/3/tv/popular" {
                return tmdbList(.series, id: 202, name: "Slow Popular Series", delay: 0.4)
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(cinemetaDelay: 5.0, hedgeDelay: 0.5, overallTimeout: 1.5)
        let task = Task { await loader.loadIfNeeded() }
        await expectEventually {
            loader.shelves.contains { $0.id == "popular-movies" }
        }
        XCTAssertTrue(loader.isLoading, "Slow shelf should still be loading")
        XCTAssertFalse(loader.shelves.contains { $0.id == "popular-series" })

        await task.value
        XCTAssertFalse(loader.isLoading)
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-series" }?.titles.map(\.name),
            ["Slow Popular Series"]
        )
    }

    // MARK: - Cinemeta fallback

    func testCinemetaStartsWhenTMDBHangsAndLaterTMDBReplacesIt() async {
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                switch request.path {
                case "/catalog/movie/top.json":
                    return cinemetaList("movie", ["Cinemeta Movie"], delay: 0.02)
                case "/catalog/series/top.json":
                    return cinemetaList("series", ["Cinemeta Series"], delay: 0.02)
                default:
                    return .json("{\"metas\":[]}")
                }
            }
            if request.path == "/3/trending/movie/week" {
                return tmdbList(.movie, id: 101, name: "TMDB Trending", delay: 0.35)
            }
            if request.path == "/3/trending/tv/week" {
                return tmdbList(.series, id: 102, name: "TMDB Trending Series", delay: 0.35)
            }
            if request.path == "/3/movie/popular" {
                return tmdbList(.movie, id: 201, name: "TMDB Popular", delay: 0.35)
            }
            if request.path == "/3/tv/popular" {
                return tmdbList(.series, id: 202, name: "TMDB Popular Series", delay: 0.35)
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(
            cinemetaDelay: 0.08,
            hedgeDelay: 0.05,
            overallTimeout: 2.0
        )
        let task = Task { await loader.loadIfNeeded() }

        await expectEventually {
            loader.shelves.first { $0.id == "popular-movies" }?.source == .cinemeta
                && loader.shelves.first { $0.id == "popular-series" }?.source == .cinemeta
        }
        XCTAssertTrue(loader.isLoading, "TMDB is still in flight when Cinemeta is shown")
        XCTAssertTrue(loader.isShowingCinemetaFallback)
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-movies" }?.titles.map(\.name),
            ["Cinemeta Movie"]
        )
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-series" }?.titles.map(\.name),
            ["Cinemeta Series"]
        )

        await task.value

        XCTAssertFalse(loader.isLoading)
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.lastLoadFailed)
        XCTAssertFalse(loader.isShowingCinemetaFallback)
        let byID = Dictionary(uniqueKeysWithValues: loader.shelves.map { ($0.id, $0) })
        XCTAssertEqual(byID["popular-movies"]?.source, .tmdb)
        XCTAssertEqual(byID["popular-movies"]?.titles.map(\.name), ["TMDB Popular"])
        XCTAssertEqual(byID["popular-series"]?.source, .tmdb)
        XCTAssertEqual(byID["popular-series"]?.titles.map(\.name), ["TMDB Popular Series"])
        XCTAssertEqual(byID["trending-movies"]?.source, .tmdb)
        XCTAssertEqual(byID["trending-movies"]?.titles.map(\.name), ["TMDB Trending"])
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertTrue(loader.shelves.allSatisfy { $0.source == .tmdb })

        let cinemetaPaths = Set(
            MockURLProtocol.requests
                .filter { $0.url.host == cinemetaHost }
                .map(\.path)
        )
        XCTAssertEqual(cinemetaPaths, ["/catalog/movie/top.json", "/catalog/series/top.json"])
    }

    func testWithoutTMDBKeyUsesRealCinemetaCatalogsAndHidesUnsupportedShelves() async {
        MockURLProtocol.setHandler { [self] request in
            switch request.percentEncodedPath {
            case "/catalog/movie/top.json":
                return cinemetaList("movie", ["Cinemeta Popular Movie"], idPrefix: "tt200")
            case "/catalog/series/top.json":
                return cinemetaList("series", ["Cinemeta Popular Series"], idPrefix: "tt210")
            case "/catalog/movie/imdbRating.json":
                return cinemetaList("movie", ["Cinemeta Top Rated Movie"], idPrefix: "tt220")
            case "/catalog/series/imdbRating.json":
                return cinemetaList("series", ["Cinemeta Top Rated Series"], idPrefix: "tt230")
            case "/catalog/movie/top/genre=Action.json":
                return cinemetaList("movie", ["Cinemeta Action Movie"], idPrefix: "tt240")
            case "/catalog/movie/top/genre=Comedy.json":
                return cinemetaList("movie", ["Cinemeta Comedy Movie"], idPrefix: "tt250")
            case "/catalog/movie/top/genre=Sci-Fi.json":
                return cinemetaList("movie", ["Cinemeta SciFi Movie"], idPrefix: "tt260")
            case "/catalog/movie/top/genre=Animation.json":
                return cinemetaList("movie", ["Cinemeta Animated Movie"], idPrefix: "tt270")
            default:
                return .json("{}", status: 404)
            }
        }

        let loader = makeLoader(tmdbKey: "")
        XCTAssertEqual(
            loader.shelfSlots.map(\.id),
            [
                "popular-movies",
                "popular-series",
                "top-rated-movies",
                "top-rated-series",
                "genre-action",
                "genre-comedy",
                "genre-scifi",
                "genre-animation"
            ],
            "TMDB-only shelves (Trending, In Cinemas, Upcoming) are hidden without a key"
        )

        await loader.loadIfNeeded()
        XCTAssertFalse(loader.isLoading)
        XCTAssertFalse(loader.isUsingTMDB)
        XCTAssertNil(loader.errorMessage)
        XCTAssertTrue(loader.isShowingCinemetaFallback)
        XCTAssertEqual(loader.shelves.map(\.id), ["popular-movies", "popular-series"])
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-movies" }?.titles.map(\.name),
            ["Cinemeta Popular Movie"]
        )
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-series" }?.titles.map(\.name),
            ["Cinemeta Popular Series"]
        )
        XCTAssertFalse(loader.shelves.contains { $0.id == "trending-movies" })
        XCTAssertFalse(loader.shelfSlots.contains { $0.id == "trending-movies" })
        XCTAssertEqual(loader.shelfSlots.count, 8)
        XCTAssertEqual(loader.heroTitles.map(\.name), ["Cinemeta Popular Movie"])

        for id in ["top-rated-movies", "top-rated-series", "genre-action", "genre-comedy", "genre-scifi", "genre-animation"] {
            loader.loadShelfIfNeeded(id: id)
        }
        await expectEventually { loader.shelves.count == 8 }

        let byID = Dictionary(uniqueKeysWithValues: loader.shelves.map { ($0.id, $0) })
        XCTAssertEqual(byID["top-rated-movies"]?.titles.map(\.name), ["Cinemeta Top Rated Movie"])
        XCTAssertEqual(byID["top-rated-series"]?.titles.map(\.name), ["Cinemeta Top Rated Series"])
        XCTAssertEqual(byID["genre-action"]?.titles.map(\.name), ["Cinemeta Action Movie"])
        XCTAssertEqual(byID["genre-comedy"]?.titles.map(\.name), ["Cinemeta Comedy Movie"])
        XCTAssertEqual(byID["genre-scifi"]?.titles.map(\.name), ["Cinemeta SciFi Movie"])
        XCTAssertEqual(byID["genre-animation"]?.titles.map(\.name), ["Cinemeta Animated Movie"])
        XCTAssertTrue(loader.shelves.allSatisfy { $0.source == .cinemeta })

        XCTAssertFalse(
            MockURLProtocol.requests.contains {
                $0.url.host == "api.themoviedb.org" || $0.url.host == "api.tmdb.org"
            }
        )
        let requestedPaths = Set(MockURLProtocol.requests.map(\.percentEncodedPath))
        XCTAssertEqual(
            requestedPaths,
            [
                "/catalog/movie/top.json",
                "/catalog/series/top.json",
                "/catalog/movie/imdbRating.json",
                "/catalog/series/imdbRating.json",
                "/catalog/movie/top/genre=Action.json",
                "/catalog/movie/top/genre=Comedy.json",
                "/catalog/movie/top/genre=Sci-Fi.json",
                "/catalog/movie/top/genre=Animation.json"
            ]
        )
    }

    // MARK: - Cancellation and loading flag

    func testIsLoadingClearsAfterCancellationAndStaleGenerationCannotClearNewLoad() async {
        MockURLProtocol.setHandler { _ in
            .json("{}", delay: 3.0)
        }

        let loader = makeLoader(cinemetaDelay: 5.0, overallTimeout: 0.4)
        let first = Task { await loader.loadIfNeeded() }
        await expectEventually { loader.isLoading }
        loader.cancel()
        XCTAssertFalse(loader.isLoading, "cancel() clears the loading flag immediately")
        await first.value
        XCTAssertFalse(loader.isLoading)

        let second = Task { await loader.loadIfNeeded() }
        await expectEventually { loader.isLoading }
        let third = Task { await loader.refresh() }
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(loader.isLoading, "Replacing a cancelled generation must keep the new load flag")
        loader.cancel()
        XCTAssertFalse(loader.isLoading)
        await second.value
        await third.value
        XCTAssertFalse(loader.isLoading)
        XCTAssertTrue(loader.shelves.isEmpty)
    }

    func testAllSourcesFailingReportsErrorAndRetryRecovers() async {
        let failing = Locked(true)
        MockURLProtocol.setHandler { [self] request in
            if failing.value {
                return .json("{}", status: 500)
            }
            if request.url.host == cinemetaHost {
                return cinemetaList("movie", ["Cinemeta Recovered"])
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(cinemetaDelay: 0.05, overallTimeout: 0.5)
        await loader.loadIfNeeded()
        XCTAssertFalse(loader.isLoading)
        XCTAssertTrue(loader.lastLoadFailed)
        XCTAssertTrue(loader.shelves.isEmpty)
        XCTAssertNotNil(loader.errorMessage)
        XCTAssertTrue(loader.errorMessage?.contains("TMDB unreachable") == true)

        failing.set(false)
        await loader.refresh()
        XCTAssertFalse(loader.isLoading)
        XCTAssertFalse(loader.lastLoadFailed)
        XCTAssertNil(loader.errorMessage)
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-movies" }?.titles.map(\.name),
            ["Popular Movie"]
        )
    }

    // MARK: - Cache and freshness

    func testCachedShelvesAppearFirstThenRefreshNeverBlanksThem() async {
        let clock = MutableDate()
        let cache = TMDBResponseCache(diskDirectory: nil, nowProvider: { clock.now })
        let refreshing = Locked(false)

        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                return .json("{\"metas\":[]}")
            }
            let suffix = refreshing.value ? " Fresh" : " Cached"
            let delay: TimeInterval = refreshing.value ? 0.6 : 0
            if let stub = allShelfTMDBStub(for: request, suffix: suffix, delay: delay) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let firstLoader = makeLoader(
            cache: cache,
            cacheEnabled: true,
            cinemetaDelay: 10.0,
            overallTimeout: 2.0
        )
        await firstLoader.loadIfNeeded()
        XCTAssertEqual(
            firstLoader.shelves.first { $0.id == "trending-movies" }?.titles.map(\.name),
            ["Trending Movie Cached"]
        )
        XCTAssertEqual(firstLoader.shelves.count, 4)

        clock.advance(7 * 60 * 60)
        refreshing.set(true)

        let loader = makeLoader(
            cache: cache,
            cacheEnabled: true,
            cinemetaDelay: 10.0,
            hedgeDelay: 0.5,
            overallTimeout: 3.0
        )
        let task = Task { await loader.loadIfNeeded() }

        await expectEventually {
            loader.shelves.count == 4
        }
        XCTAssertTrue(loader.isLoading, "Cached shelves should be visible while the refresh is in flight")
        XCTAssertEqual(
            loader.shelves.first { $0.id == "trending-movies" }?.titles.map(\.name),
            ["Trending Movie Cached"],
            "Stale cache is shown immediately before the network refresh finishes"
        )
        XCTAssertFalse(loader.shelves.isEmpty)

        await task.value
        XCTAssertFalse(loader.isLoading)
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.lastLoadFailed)
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertEqual(
            loader.shelves.first { $0.id == "trending-movies" }?.titles.map(\.name),
            ["Trending Movie Fresh"]
        )
        XCTAssertEqual(
            loader.shelves.first { $0.id == "popular-movies" }?.titles.map(\.name),
            ["Popular Movie Fresh"]
        )
    }

    func testStaleCachedShelvesSurviveFailedRefresh() async {
        let clock = MutableDate()
        let cache = TMDBResponseCache(diskDirectory: nil, nowProvider: { clock.now })
        let failing = Locked(false)

        MockURLProtocol.setHandler { [self] request in
            if failing.value {
                // A genuine TMDB 401 is authoritative: it must surface instead of
                // being masked by either TMDBClient's or HomeFeedLoader's cache.
                return .json(
                    #"{"success":false,"status_code":7,"status_message":"Invalid API key"}"#,
                    status: 401
                )
            }
            if request.url.host == cinemetaHost {
                return .json("{\"metas\":[]}")
            }
            if let stub = allShelfTMDBStub(for: request, suffix: " Cached") {
                return stub
            }
            return .json("{}", status: 404)
        }

        let firstLoader = makeLoader(
            cache: cache,
            cacheEnabled: true,
            cinemetaDelay: 10.0,
            overallTimeout: 2.0
        )
        await firstLoader.loadIfNeeded()
        XCTAssertEqual(firstLoader.shelves.count, 4)

        clock.advance(7 * 60 * 60)
        failing.set(true)

        let loader = makeLoader(
            cache: cache,
            cacheEnabled: true,
            cinemetaDelay: 10.0,
            overallTimeout: 0.5
        )
        await loader.loadIfNeeded()

        XCTAssertFalse(loader.isLoading)
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertEqual(
            loader.shelves.first { $0.id == "trending-movies" }?.titles.map(\.name),
            ["Trending Movie Cached"],
            "A failed refresh must keep the cached shelves on screen"
        )
        XCTAssertTrue(loader.lastLoadFailed)
    }

    func testStaleCacheStandingInForTMDBStillRetriesWhenNetworkReturns() async {
        let clock = MutableDate()
        let cache = TMDBResponseCache(diskDirectory: nil, nowProvider: { clock.now })
        let blocked = Locked(false)
        MockURLProtocol.setHandler { [self] request in
            if blocked.value {
                return .json("<html>blocked</html>", status: 403)
            }
            return allShelfTMDBStub(for: request) ?? .json("{\"metas\":[]}")
        }
        let first = makeLoader(cache: cache, cacheEnabled: true, cinemetaDelay: 10)
        await first.loadIfNeeded()

        clock.advance(7 * 60 * 60)
        blocked.set(true)
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let loader = makeLoader(
            cache: cache,
            cacheEnabled: true,
            cinemetaDelay: 10,
            nowProvider: { clock.now },
            pathObserver: observer
        )
        await loader.loadIfNeeded()
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertTrue(loader.lastLoadFailed, "Last-good data must not count as a successful refresh")

        blocked.set(false)
        observer.simulatePathChange()
        await expectEventually { !loader.lastLoadFailed && !loader.isLoading }
    }

    func testHeroTitlesAreEnrichedWithDetails() async {
        MockURLProtocol.setHandler { [self] request in
            allShelfTMDBStub(for: request) ?? .json("{\"metas\":[]}")
        }
        let loader = makeLoader(cinemetaDelay: 10)
        await loader.loadIfNeeded()
        await expectEventually { loader.heroTitles.first?.genres == ["Drama"] }
        XCTAssertEqual(loader.heroTitles.first?.imdbID, "tt0101")
    }

    func testFreshDataIsNotRefetchedOnReentryButStaleDataIs() async {
        let clock = MutableDate()
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                return .json("{\"metas\":[]}")
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(
            cinemetaDelay: 10.0,
            freshnessWindow: 6 * 60 * 60,
            nowProvider: { clock.now }
        )
        await loader.loadIfNeeded()
        XCTAssertEqual(loader.shelves.count, 4)
        await expectEventually { loader.heroTitles.first?.genres == ["Drama"] }
        let firstCount = MockURLProtocol.requestCount

        await loader.loadIfNeeded()
        XCTAssertEqual(
            MockURLProtocol.requestCount,
            firstCount,
            "Returning to Home while data is fresh must not refetch"
        )
        await loader.handleForeground()
        XCTAssertEqual(MockURLProtocol.requestCount, firstCount)

        clock.advance(6 * 60 * 60 + 60)
        await loader.loadIfNeeded()
        XCTAssertGreaterThan(MockURLProtocol.requestCount, firstCount)
        XCTAssertEqual(loader.shelves.count, 4)
        XCTAssertFalse(loader.isLoading)
    }

    // MARK: - Network path and foreground retry

    func testPathReturnRetriesFailedLoadOnceThenStops() async {
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let failing = Locked(true)
        MockURLProtocol.setHandler { [self] request in
            if failing.value {
                return .json("{}", status: 500)
            }
            if request.url.host == cinemetaHost {
                return cinemetaList("movie", ["Cinemeta Fallback"])
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(
            cinemetaDelay: 0.05,
            overallTimeout: 0.4,
            pathObserver: observer
        )
        await loader.loadIfNeeded()
        XCTAssertTrue(loader.lastLoadFailed)
        XCTAssertFalse(loader.isLoading)
        XCTAssertNotNil(loader.errorMessage)
        XCTAssertTrue(loader.shelves.isEmpty)
        let failedCount = MockURLProtocol.requestCount
        XCTAssertGreaterThan(failedCount, 0)

        failing.set(false)
        observer.simulatePathChange(isSatisfied: true)
        await expectEventually {
            loader.shelves.count == 4 && !loader.isLoading
        }
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.lastLoadFailed)
        // The slower fallback request of the same load may still be starting.
        try? await Task.sleep(nanoseconds: 200_000_000)
        let successCount = MockURLProtocol.requestCount
        XCTAssertGreaterThan(successCount, failedCount)

        observer.simulatePathChange(isSatisfied: true)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(
            MockURLProtocol.requestCount,
            successCount,
            "A healthy fresh load must not retry on every path update"
        )
        XCTAssertEqual(loader.shelves.count, 4)

        await loader.handleForeground()
        XCTAssertEqual(MockURLProtocol.requestCount, successCount)
    }

    func testPathReturnRetriesWhenShowingCinemetaFallback() async {
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let tmdbReachable = Locked(false)
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == cinemetaHost {
                return cinemetaList("movie", ["Cinemeta Movie"], delay: 0.02)
            }
            guard tmdbReachable.value else {
                return .json("{}", delay: 2.0)
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(
            cinemetaDelay: 0.06,
            hedgeDelay: 0.05,
            overallTimeout: 0.5,
            pathObserver: observer
        )
        let initial = Task { await loader.loadIfNeeded() }
        await expectEventually { loader.isShowingCinemetaFallback }
        await initial.value
        XCTAssertFalse(loader.isLoading)
        XCTAssertTrue(loader.isShowingCinemetaFallback)
        XCTAssertTrue(loader.shelves.contains { $0.source == .cinemeta })

        tmdbReachable.set(true)
        observer.simulatePathChange(isSatisfied: true)
        await expectEventually {
            !loader.isShowingCinemetaFallback && !loader.isLoading && loader.shelves.count == 4
        }
        XCTAssertTrue(loader.shelves.allSatisfy { $0.source == .tmdb })
    }

    func testForegroundRetriesFailedLoadOnceThenStopsWhenHealthy() async {
        let failing = Locked(true)
        MockURLProtocol.setHandler { [self] request in
            if failing.value {
                return .json("{}", status: 500)
            }
            if request.url.host == cinemetaHost {
                return cinemetaList("movie", ["Cinemeta Fallback"])
            }
            if let stub = allShelfTMDBStub(for: request) {
                return stub
            }
            return .json("{}", status: 404)
        }

        let loader = makeLoader(cinemetaDelay: 0.05, overallTimeout: 0.4)
        await loader.loadIfNeeded()
        XCTAssertTrue(loader.lastLoadFailed)
        XCTAssertFalse(loader.isLoading)
        XCTAssertTrue(loader.shelves.isEmpty)
        let failedCount = MockURLProtocol.requestCount

        failing.set(false)
        await loader.handleForeground()
        XCTAssertFalse(loader.isLoading)
        XCTAssertFalse(loader.lastLoadFailed)
        XCTAssertNil(loader.errorMessage)
        XCTAssertEqual(loader.shelves.count, 4)
        let healthyCount = MockURLProtocol.requestCount
        XCTAssertGreaterThan(healthyCount, failedCount)

        await loader.handleForeground()
        XCTAssertEqual(
            MockURLProtocol.requestCount,
            healthyCount,
            "A healthy fresh load must not refetch on every foreground"
        )
        XCTAssertEqual(loader.shelves.count, 4)
    }
}

// MARK: - PreviewTitleResolver

@MainActor
final class PreviewTitleResolverTests: XCTestCase {
    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value

        init(_ value: Value) {
            self.stored = value
        }

        var value: Value {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func mutate<R>(_ body: (inout Value) -> R) -> R {
            lock.lock()
            defer { lock.unlock() }
            return body(&stored)
        }
    }

    private static let tmdbTitle = Title(tmdbID: 603, name: "The Matrix")
    private static let cinemetaTitle = Title(
        tmdbID: CinemetaFallbackClient.fallbackTMDBID(for: "tt0133093"),
        externalIDs: ExternalIDs(imdbID: "tt0133093"),
        name: "The Matrix",
        kind: .movie
    )

    func testWithoutKeyUsesCinemetaAndNeverCallsTMDB() async {
        let tmdbCalls = Locked(0)
        let cinemetaCalls = Locked(0)
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: false,
            tmdb: {
                tmdbCalls.mutate { $0 += 1 }
                return Self.tmdbTitle
            },
            cinemeta: {
                cinemetaCalls.mutate { $0 += 1 }
                return Self.cinemetaTitle
            }
        )
        XCTAssertEqual(title, Self.cinemetaTitle)
        XCTAssertEqual(tmdbCalls.value, 0)
        XCTAssertEqual(cinemetaCalls.value, 1)
    }

    func testWithoutKeyReturnsNilWhenCinemetaFails() async {
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: false,
            tmdb: { Self.tmdbTitle },
            cinemeta: { throw URLError(.cannotFindHost) }
        )
        XCTAssertNil(title)
    }

    func testWithKeyCinemetaStartsAfterHedgeWhenTMDBHangs() async {
        let cinemetaCalls = Locked(0)
        let start = Date()
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: true,
            hedgeDelay: 0.08,
            tmdb: {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                return Self.tmdbTitle
            },
            cinemeta: {
                cinemetaCalls.mutate { $0 += 1 }
                return Self.cinemetaTitle
            }
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(title, Self.cinemetaTitle)
        XCTAssertEqual(cinemetaCalls.value, 1)
        XCTAssertGreaterThanOrEqual(elapsed, 0.06)
        XCTAssertLessThan(elapsed, 0.5)
    }

    func testWithKeyCinemetaStartsImmediatelyWhenTMDBFailsFast() async {
        let start = Date()
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: true,
            hedgeDelay: 2.0,
            tmdb: { throw URLError(.cannotConnectToHost) },
            cinemeta: { Self.cinemetaTitle }
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(title, Self.cinemetaTitle)
        XCTAssertLessThan(elapsed, 0.5, "A fast TMDB failure should not wait for the hedge delay")
    }

    func testWithKeyFastTMDBAnswerSkipsCinemeta() async {
        let cinemetaCalls = Locked(0)
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: true,
            hedgeDelay: 0.3,
            tmdb: { Self.tmdbTitle },
            cinemeta: {
                cinemetaCalls.mutate { $0 += 1 }
                return Self.cinemetaTitle
            }
        )
        XCTAssertEqual(title, Self.tmdbTitle)
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(cinemetaCalls.value, 0)
    }

    func testWithKeyNilTMDBResultFallsBackToCinemeta() async {
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: true,
            hedgeDelay: 1.0,
            tmdb: { nil },
            cinemeta: { Self.cinemetaTitle }
        )
        XCTAssertEqual(title, Self.cinemetaTitle)
    }

    func testBothSourcesFailingReturnsNil() async {
        let title = await PreviewTitleResolver.resolve(
            hasTMDBKey: true,
            hedgeDelay: 0.02,
            tmdb: { throw URLError(.cannotConnectToHost) },
            cinemeta: { throw URLError(.cannotFindHost) }
        )
        XCTAssertNil(title)
    }
}
