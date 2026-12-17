import XCTest
@testable import Vesper

final class RecommendationServiceTests: XCTestCase {
    private var temporaryDirectories: [URL] = []
    private let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15
    private let profileID = UUID(uuidString: "66666666-6666-6666-6666-666666666666")!

    override func tearDownWithError() throws {
        MockURLProtocol.reset()
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try super.tearDownWithError()
    }

    private func makeStore(_ label: String) throws -> (LocalStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperRecommendationService-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return (LocalStore(baseDirectory: directory), directory)
    }

    private var testConfig: RecommendationConfiguration {
        var config = RecommendationConfiguration()
        config.tmdbRequestTimeout = 0.4
        config.tmdbPhaseTimeout = 0.8
        config.candidateFetchTimeout = 0.8
        config.maxRequestsInFlight = 4
        return config
    }

    private func makeTMDB(session: URLSession, key: String) -> TMDBClient {
        TMDBClient(
            session: session,
            baseURL: URL(string: "https://api.themoviedb.org/3")!,
            apiKey: key,
            maxAttempts: 1,
            retryDelay: 0,
            requestTimeout: 0.4,
            responseCache: TMDBResponseCache(diskDirectory: nil, nowProvider: { [now] in now }),
            cacheEnabled: true,
            hedgeDelay: 0,
            overallTimeout: 0.6,
            retryAfterCap: 0,
            networkPathObserver: nil
        )
    }

    private func makeService(
        store: LocalStore,
        session: URLSession,
        key: String,
        config: RecommendationConfiguration? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> RecommendationService {
        RecommendationService(
            store: store,
            tmdbClient: makeTMDB(session: session, key: key),
            cinemetaClient: CinemetaFallbackClient(
                stremioClient: StremioAddonClient(session: session, perAddonTimeout: 1)
            ),
            config: config ?? testConfig,
            tmdbKeyProvider: { key },
            nowProvider: nowProvider
        )
    }

    // MARK: - JSON helpers

    private func jsonStub(_ object: Any, status: Int = 200) -> MockURLProtocol.Stub {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return MockURLProtocol.Stub(
            statusCode: status,
            headers: ["Content-Type": "application/json"],
            body: data
        )
    }

    private func tmdbMovieItem(
        id: Int,
        name: String,
        genreIDs: [Int],
        rating: Double = 8.0,
        votes: Int = 1000,
        date: String = "2020-01-01",
        language: String = "en"
    ) -> [String: Any] {
        [
            "id": id,
            "title": name,
            "media_type": "movie",
            "genre_ids": genreIDs,
            "vote_average": rating,
            "vote_count": votes,
            "release_date": date,
            "original_language": language,
            "popularity": 50.0
        ]
    }

    private func tmdbSeriesItem(
        id: Int,
        name: String,
        genreIDs: [Int],
        rating: Double = 8.0,
        votes: Int = 1000,
        date: String = "2020-01-01"
    ) -> [String: Any] {
        [
            "id": id,
            "name": name,
            "media_type": "tv",
            "genre_ids": genreIDs,
            "vote_average": rating,
            "vote_count": votes,
            "first_air_date": date,
            "original_language": "en",
            "popularity": 45.0
        ]
    }

    private func cinemetaPreview(
        id: String,
        type: String,
        name: String,
        genres: [String],
        rating: Double = 8.0
    ) -> [String: Any] {
        [
            "id": id,
            "type": type,
            "name": name,
            "genres": genres,
            "imdbRating": rating,
            "releaseInfo": "2020",
            "poster": "https://images.example.com/\(id).jpg"
        ]
    }

    private func cinemetaCatalog(_ metas: [[String: Any]]) -> MockURLProtocol.Stub {
        jsonStub(["metas": metas])
    }

    private func cinemetaMeta(
        id: String,
        type: String,
        name: String,
        genres: [String],
        rating: Double = 8.3,
        videos: [[String: Any]] = [],
        cast: [String] = [],
        director: [String] = []
    ) -> MockURLProtocol.Stub {
        jsonStub([
            "meta": [
                "id": id,
                "type": type,
                "name": name,
                "genres": genres,
                "imdbRating": rating,
                "releaseInfo": "2020",
                "cast": cast,
                "director": director,
                "videos": videos
            ]
        ])
    }

    // MARK: - TMDB discovery endpoints

    func testTMDBDiscoveryEndpointsAndTasteMetadata() async throws {
        MockURLProtocol.setHandler { [self] request in
            let path = request.url.path
            if path.hasSuffix("/movie/603/recommendations") {
                return jsonStub([
                    "results": [
                        tmdbMovieItem(id: 1, name: "Sci-Fi Sequel", genreIDs: [878, 53], rating: 7.5, votes: 1200, date: "2003-05-15")
                    ]
                ])
            }
            if path.hasSuffix("/tv/1396/similar") {
                return jsonStub([
                    "results": [
                        tmdbSeriesItem(id: 2, name: "Crime Series", genreIDs: [18, 80])
                    ]
                ])
            }
            if path.hasSuffix("/trending/all/week") {
                return jsonStub([
                    "results": [
                        tmdbMovieItem(id: 3, name: "Trending Movie", genreIDs: [28]),
                        tmdbSeriesItem(id: 4, name: "Trending Series", genreIDs: [10765])
                    ]
                ])
            }
            if path.hasSuffix("/discover/movie") {
                return jsonStub([
                    "results": [
                        tmdbMovieItem(id: 5, name: "Discovered", genreIDs: [878])
                    ]
                ])
            }
            if path.hasSuffix("/movie/603") {
                return jsonStub([
                    "id": 603,
                    "title": "The Matrix",
                    "genres": [
                        ["id": 878, "name": "Science Fiction"],
                        ["id": 28, "name": "Action"]
                    ],
                    "release_date": "1999-03-31",
                    "runtime": 136,
                    "vote_average": 8.2,
                    "vote_count": 25_000,
                    "popularity": 100.0,
                    "original_language": "en",
                    "external_ids": ["imdb_id": "tt0133093"],
                    "keywords": [
                        "keywords": [
                            ["id": 1, "name": "martial arts"],
                            ["id": 2, "name": "cyberpunk"]
                        ]
                    ],
                    "created_by": [
                        ["id": 7, "name": "Creator"]
                    ],
                    "credits": [
                        "crew": [
                            ["id": 8, "name": "Director", "job": "Director"]
                        ],
                        "cast": [
                            ["id": 10, "name": "Keanu", "order": 0],
                            ["id": 11, "name": "Carrie", "order": 1]
                        ]
                    ]
                ])
            }
            if path.hasSuffix("/tv/95396") {
                return jsonStub([
                    "id": 95396,
                    "name": "Severance",
                    "genres": [["id": 18, "name": "Drama"]],
                    "first_air_date": "2022-02-18",
                    "vote_average": 8.7,
                    "vote_count": 3000,
                    "original_language": "en",
                    "external_ids": ["imdb_id": "tt11280740"],
                    "keywords": [
                        "results": [
                            ["id": 3, "name": "office"]
                        ]
                    ],
                    "credits": [
                        "cast": [
                            ["id": 12, "name": "Adam Scott", "order": 0]
                        ]
                    ]
                ])
            }
            return jsonStub([:], status: 404)
        }

        let session = MockURLProtocol.makeSession()
        let client = makeTMDB(session: session, key: "test-key")

        let movieEntries = try await client.recommendations(tmdbID: 603, kind: .movie)
        XCTAssertEqual(movieEntries.count, 1)
        XCTAssertEqual(movieEntries[0].title.kind, .movie)
        XCTAssertEqual(movieEntries[0].title.genres, ["Sci-Fi", "Thriller"])
        XCTAssertEqual(movieEntries[0].voteCount, 1200)
        XCTAssertEqual(movieEntries[0].originalLanguage, "en")
        XCTAssertEqual(movieEntries[0].popularity, 50.0)

        let seriesEntries = try await client.similar(tmdbID: 1396, kind: .series)
        XCTAssertEqual(seriesEntries[0].title.kind, .series)
        XCTAssertEqual(seriesEntries[0].title.genres, ["Drama", "Crime"])
        XCTAssertEqual(seriesEntries[0].title.releaseDate, "2020-01-01")

        let trending = try await client.trendingEntries(kind: nil)
        XCTAssertEqual(trending.map(\.title.kind), [.movie, .series])
        XCTAssertEqual(trending[1].title.genres, ["Sci-Fi"])

        let discovered = try await client.discover(
            kind: .movie,
            genreIDs: [878],
            keywordIDs: [10],
            personIDs: [20],
            voteCountMinimum: 50
        )
        XCTAssertEqual(discovered.first?.title.genres, ["Sci-Fi"])
        let discoverRequest = try XCTUnwrap(
            MockURLProtocol.requests.last { $0.path.hasSuffix("/discover/movie") }
        )
        XCTAssertEqual(discoverRequest.queryValue("with_genres"), "878")
        XCTAssertEqual(discoverRequest.queryValue("with_keywords"), "10")
        XCTAssertEqual(discoverRequest.queryValue("with_people"), "20")
        XCTAssertEqual(discoverRequest.queryValue("sort_by"), "popularity.desc")
        XCTAssertEqual(discoverRequest.queryValue("vote_count.gte"), "50")
        XCTAssertEqual(discoverRequest.queryValue("include_adult"), "false")
        XCTAssertEqual(discoverRequest.queryValue("page"), "1")

        let metadata = try await client.tasteMetadata(tmdbID: 603, kind: .movie)
        XCTAssertEqual(metadata.title.name, "The Matrix")
        XCTAssertEqual(metadata.title.imdbID, "tt0133093")
        XCTAssertEqual(metadata.keywords.map(\.name), ["martial arts", "cyberpunk"])
        XCTAssertEqual(metadata.people.map(\.name), ["Creator", "Director", "Keanu", "Carrie"])
        XCTAssertEqual(metadata.originalLanguage, "en")
        XCTAssertEqual(metadata.voteCount, 25_000)
        XCTAssertEqual(metadata.popularity, 100.0)
        let tasteRequest = try XCTUnwrap(MockURLProtocol.requests.last { $0.path.hasSuffix("/movie/603") })
        XCTAssertEqual(tasteRequest.queryValue("append_to_response"), "keywords,credits,external_ids")

        let seriesMetadata = try await client.tasteMetadata(tmdbID: 95396, kind: .series)
        XCTAssertEqual(seriesMetadata.keywords.map(\.name), ["office"])
        XCTAssertEqual(seriesMetadata.people.map(\.name), ["Adam Scott"])
        XCTAssertEqual(seriesMetadata.title.imdbID, "tt11280740")
    }

    // MARK: - TMDB dead -> Cinemeta

    func testTMDBDeadFallsBackToCinemetaCandidatesAndCaches() async throws {
        let (store, directory) = try makeStore("cinemeta-fallback")
        let seed = Title(
            tmdbID: 603,
            externalIDs: ExternalIDs(imdbID: "tt0133093"),
            name: "The Matrix",
            kind: .movie,
            releaseDate: "1999-03-31",
            genres: ["Science Fiction"],
            rating: 8.2
        )
        let state = ProfileState(
            library: [Vesper.LibraryItem(profileID: profileID, title: seed, addedAt: now)]
        )
        let sciFiMovies = (1...5).map { index in
            cinemetaPreview(id: "tt100\(index)", type: "movie", name: "Sci-Fi Movie \(index)", genres: ["Sci-Fi"], rating: 8.1)
        }
        let sciFiSeries = (1...4).map { index in
            cinemetaPreview(id: "tt200\(index)", type: "series", name: "Sci-Fi Series \(index)", genres: ["Sci-Fi"], rating: 8.0)
        }
        let ratingMovies = (1...4).map { index in
            cinemetaPreview(id: "tt300\(index)", type: "movie", name: "Rated Sci-Fi \(index)", genres: ["Sci-Fi"], rating: 8.9)
        }
        let topMovies = (1...4).map { index in
            cinemetaPreview(id: "tt400\(index)", type: "movie", name: "Top Movie \(index)", genres: ["Comedy"], rating: 7.4)
        }
        let topSeries = (1...4).map { index in
            cinemetaPreview(id: "tt500\(index)", type: "series", name: "Top Series \(index)", genres: ["Drama"], rating: 7.6)
        }

        MockURLProtocol.setHandler { [self] request in
            let host = request.url.host ?? ""
            if host.contains("tmdb") {
                return MockURLProtocol.Stub(error: URLError(.cannotConnectToHost))
            }
            if host.contains("cinemeta") {
                let path = request.url.path
                if path.contains("/meta/movie/tt0133093") {
                    return self.cinemetaMeta(
                        id: "tt0133093",
                        type: "movie",
                        name: "The Matrix",
                        genres: ["Sci-Fi", "Action"],
                        rating: 8.7,
                        cast: ["Keanu Reeves"],
                        director: ["Lana Wachowski"]
                    )
                }
                if path.contains("/meta/") {
                    return MockURLProtocol.Stub(statusCode: 404, body: Data())
                }
                if path.contains("/catalog/movie/imdbRating") {
                    return self.cinemetaCatalog(ratingMovies)
                }
                if path.contains("/catalog/movie/top/genre=Sci-Fi") {
                    return self.cinemetaCatalog(sciFiMovies)
                }
                if path.contains("/catalog/series/top/genre=Sci-Fi") {
                    return self.cinemetaCatalog(sciFiSeries)
                }
                if path.contains("/catalog/movie/top") {
                    return self.cinemetaCatalog(topMovies)
                }
                if path.contains("/catalog/series/top") {
                    return self.cinemetaCatalog(topSeries)
                }
            }
            return MockURLProtocol.Stub(statusCode: 404, body: Data())
        }

        let session = MockURLProtocol.makeSession()
        let service = makeService(store: store, session: session, key: "test-key")
        let cached = await service.refreshShelves(profileID: profileID, state: state, now: now)
        let result = try XCTUnwrap(cached)

        XCTAssertEqual(result.candidateSource, "cinemeta")
        XCTAssertFalse(result.shelves.isEmpty)
        XCTAssertTrue(result.isColdStart, "one Library signal is cold start")
        let topPicks = try XCTUnwrap(result.shelves.first { $0.kind == .topPicks })
        XCTAssertFalse(topPicks.items.contains { $0.title.name == seed.name })
        XCTAssertTrue(result.shelves.allSatisfy { !$0.items.isEmpty })

        // TMDB was attempted (key present) and Cinemeta genre catalogs supplied candidates.
        let requests = MockURLProtocol.requests
        XCTAssertTrue(requests.contains { ($0.url.host ?? "").contains("tmdb") })
        let cinemetaGenreRequests = requests.filter {
            ($0.url.host ?? "").contains("cinemeta")
                && $0.percentEncodedPath.contains("genre=Sci-Fi")
        }
        XCTAssertFalse(cinemetaGenreRequests.isEmpty)
        XCTAssertTrue(cinemetaGenreRequests.contains { $0.percentEncodedPath.contains("/catalog/movie/top") })
        XCTAssertFalse(requests.contains {
            ($0.url.host ?? "").contains("cinemeta") && $0.percentEncodedPath.contains("genre=Romance")
        })

        // Extracted features were cached under this Profile's own directory.
        let featuresURL = directory
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(profileID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("recommendations", isDirectory: true)
            .appendingPathComponent("features.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: featuresURL.path))
        let featureCache = try await store.loadRecommendationCache(
            TasteFeatureCacheFile.self,
            name: RecommendationService.featuresCacheName,
            profileID: profileID
        )
        let seedFeatures = try XCTUnwrap(featureCache?.entries[TitleIdentity(title: seed).key])
        XCTAssertEqual(seedFeatures.source, "cinemeta")
        XCTAssertTrue(seedFeatures.features.people.contains { $0.name == "Keanu Reeves" })
        XCTAssertTrue(seedFeatures.features.people.contains { $0.name == "Lana Wachowski" })
        XCTAssertTrue(seedFeatures.features.genres.contains("Sci-Fi"))

        // Shelves are persisted for instant next-launch display.
        let loadedSaved = await service.loadCachedShelves(profileID: profileID)
        let saved = try XCTUnwrap(loadedSaved)
        XCTAssertEqual(saved.fingerprint, result.fingerprint)
        XCTAssertEqual(saved.shelves, result.shelves)
        XCTAssertEqual(saved.dayStamp, "2027-01-15")

        // A second refresh reuses the cached feature extraction instead of
        // calling Cinemeta meta for the seed again.
        let metaRequestsBefore = MockURLProtocol.requests.filter {
            $0.url.path.contains("/meta/movie/tt0133093")
        }.count
        XCTAssertEqual(metaRequestsBefore, 1)
        _ = await service.refreshShelves(profileID: profileID, state: state, now: now)
        let metaRequestsAfter = MockURLProtocol.requests.filter {
            $0.url.path.contains("/meta/movie/tt0133093")
        }.count
        XCTAssertEqual(metaRequestsAfter, 1)

        // A quiet refresh failure returns nil but leaves the last-good cache.
        MockURLProtocol.setHandler { _ in MockURLProtocol.Stub(error: URLError(.notConnectedToInternet)) }
        let failed = await service.refreshShelves(profileID: profileID, state: state, now: now.addingTimeInterval(60))
        XCTAssertNil(failed)
        let loadedRetained = await service.loadCachedShelves(profileID: profileID)
        let retained = try XCTUnwrap(loadedRetained)
        XCTAssertEqual(retained.fingerprint, result.fingerprint)
        XCTAssertEqual(retained.shelves, result.shelves)
    }

    // MARK: - Cold start

    func testColdStartPickerSuggestionsAndDismissal() async throws {
        let (store, _) = try makeStore("cold-start")
        let movieMetas = (1...3).map { index in
            cinemetaPreview(id: "tt600\(index)", type: "movie", name: "Popular Movie \(index)", genres: ["Action"], rating: 8.0)
        }
        let seriesMetas = (1...3).map { index in
            cinemetaPreview(id: "tt700\(index)", type: "series", name: "Popular Series \(index)", genres: ["Drama"], rating: 8.0)
        }
        MockURLProtocol.setHandler { [self] request in
            let path = request.url.path
            if path.contains("/catalog/movie/top") { return self.cinemetaCatalog(movieMetas) }
            if path.contains("/catalog/series/top") { return self.cinemetaCatalog(seriesMetas) }
            if path.contains("/catalog/") { return self.cinemetaCatalog([]) }
            return MockURLProtocol.Stub(statusCode: 404, body: Data())
        }
        let session = MockURLProtocol.makeSession()
        // No TMDB key: Cinemeta exploration is the normal source.
        let service = makeService(store: store, session: session, key: "")

        let emptyState = ProfileState()
        let firstCached = await service.refreshShelves(profileID: profileID, state: emptyState, now: now)
        let result = try XCTUnwrap(firstCached)
        XCTAssertTrue(result.isColdStart)
        XCTAssertEqual(result.signalCount, 0)
        XCTAssertEqual(result.candidateSource, "cinemeta")
        XCTAssertTrue(result.shelves.isEmpty, "No empty personal shelves on cold start")
        XCTAssertFalse(result.pickerSuggestions.isEmpty)
        XCTAssertLessThanOrEqual(result.pickerSuggestions.count, 8)

        var dismissedState = emptyState
        dismissedState.recommendations.onboarding.isPickerDismissed = true
        let dismissedCached = await service.refreshShelves(profileID: profileID, state: dismissedState, now: now)
        let dismissedResult = try XCTUnwrap(dismissedCached)
        XCTAssertTrue(dismissedResult.pickerSuggestions.isEmpty)
        XCTAssertTrue(dismissedResult.shelves.isEmpty)

        var disabledState = dismissedState
        disabledState.recommendations.onboarding.isEnabled = false
        let beforeCount = MockURLProtocol.requestCount
        let disabledCached = await service.refreshShelves(profileID: profileID, state: disabledState, now: now)
        let disabledResult = try XCTUnwrap(disabledCached)
        XCTAssertFalse(disabledResult.isEnabled)
        XCTAssertTrue(disabledResult.shelves.isEmpty)
        XCTAssertTrue(disabledResult.pickerSuggestions.isEmpty)
        XCTAssertEqual(MockURLProtocol.requestCount, beforeCount, "Disabled recommendations skip network work")
    }

    // MARK: - More Like This

    func testMoreLikeThisTMDBPathExcludesSelfAndWatched() async throws {
        let (store, _) = try makeStore("more-like-tmdb")
        let title = Title(tmdbID: 603, externalIDs: ExternalIDs(imdbID: "tt0133093"), name: "The Matrix", kind: .movie, releaseDate: "1999-03-31", genres: ["Sci-Fi"], rating: 8.2)
        let watched = Title(tmdbID: 700, name: "Watched Similar", kind: .movie, genres: ["Sci-Fi"], rating: 8.0)
        let profileState = ProfileState(
            watchProgress: [WatchProgress(profileID: profileID, target: .title(titleID: watched.id), positionSeconds: 100, durationSeconds: 100, isCompleted: true, updatedAt: now)]
        )
        MockURLProtocol.setHandler { [self] request in
            let path = request.url.path
            if path.hasSuffix("/movie/603/recommendations") {
                return jsonStub([
                    "results": [
                        tmdbMovieItem(id: 603, name: "The Matrix", genreIDs: [878]),
                        tmdbMovieItem(id: 700, name: "Watched Similar", genreIDs: [878]),
                        tmdbMovieItem(id: 701, name: "Similar One", genreIDs: [878, 53], rating: 8.1),
                        tmdbMovieItem(id: 702, name: "Similar Two", genreIDs: [878], rating: 7.9)
                    ]
                ])
            }
            if path.hasSuffix("/movie/603/similar") {
                return jsonStub([
                    "results": [
                        tmdbMovieItem(id: 703, name: "Similar Three", genreIDs: [878], rating: 8.0)
                    ]
                ])
            }
            if path.hasSuffix("/discover/movie") {
                return jsonStub([
                    "results": [
                        tmdbMovieItem(id: 704, name: "Discovered Similar", genreIDs: [878], rating: 7.7)
                    ]
                ])
            }
            if path.hasSuffix("/movie/603") {
                return jsonStub([
                    "id": 603,
                    "title": "The Matrix",
                    "genres": [["id": 878, "name": "Science Fiction"]],
                    "release_date": "1999-03-31",
                    "vote_average": 8.2,
                    "vote_count": 25_000,
                    "original_language": "en",
                    "keywords": ["keywords": [["id": 1, "name": "cyberpunk"]]],
                    "credits": ["cast": [["id": 10, "name": "Keanu", "order": 0]]]
                ])
            }
            return jsonStub([:], status: 404)
        }
        let session = MockURLProtocol.makeSession()
        let service = makeService(store: store, session: session, key: "test-key")
        let results = await service.moreLikeThis(
            for: title,
            profileID: profileID,
            profileState: profileState,
            now: now
        )
        let ids = Set(results.map(\.identity.key))
        XCTAssertFalse(results.isEmpty)
        XCTAssertFalse(ids.contains("movie:603"), "More Like This excludes the Title itself")
        XCTAssertFalse(ids.contains("movie:700"), "More Like This excludes watched Titles")
        XCTAssertTrue(ids.contains("movie:701"))
        XCTAssertTrue(ids.contains("movie:703"))
    }

    func testMoreLikeThisFallsBackToCinemetaWhenTMDBFails() async throws {
        let (store, _) = try makeStore("more-like-cinemeta")
        let title = Title(tmdbID: 603, externalIDs: ExternalIDs(imdbID: "tt0133093"), name: "The Matrix", kind: .movie, releaseDate: "1999-03-31", genres: ["Sci-Fi"], rating: 8.2)
        let metas = [
            cinemetaPreview(id: "tt0133093", type: "movie", name: "The Matrix", genres: ["Sci-Fi"], rating: 8.7),
            cinemetaPreview(id: "tt8001", type: "movie", name: "Genre Pick One", genres: ["Sci-Fi"], rating: 8.0),
            cinemetaPreview(id: "tt8002", type: "movie", name: "Genre Pick Two", genres: ["Sci-Fi"], rating: 7.8),
            cinemetaPreview(id: "tt8003", type: "movie", name: "Genre Pick Three", genres: ["Sci-Fi"], rating: 7.6)
        ]
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            if host.contains("tmdb") {
                return MockURLProtocol.Stub(error: URLError(.cannotConnectToHost))
            }
            if host.contains("cinemeta") {
                if request.url.path.contains("/catalog/") {
                    return self.cinemetaCatalog(metas)
                }
                return MockURLProtocol.Stub(statusCode: 404, body: Data())
            }
            return MockURLProtocol.Stub(statusCode: 404, body: Data())
        }
        let session = MockURLProtocol.makeSession()
        let service = makeService(store: store, session: session, key: "test-key")
        let results = await service.moreLikeThis(
            for: title,
            profileID: profileID,
            profileState: ProfileState(),
            now: now
        )
        let names = results.map(\.title.name)
        XCTAssertFalse(results.isEmpty)
        XCTAssertFalse(names.contains("The Matrix"))
        XCTAssertTrue(names.contains("Genre Pick One"))
        XCTAssertTrue(MockURLProtocol.requests.contains {
            ($0.url.host ?? "").contains("cinemeta") && $0.percentEncodedPath.contains("genre=Sci-Fi")
        })
    }

    // MARK: - Next Up integration

    func testRefreshShelvesComputesNextUpFromCinemetaEpisodes() async throws {
        let (store, _) = try makeStore("next-up")
        let show = Title(
            tmdbID: -123456,
            externalIDs: ExternalIDs(imdbID: "tt0903747"),
            name: "Breaking Bad",
            kind: .series,
            releaseDate: "2008-01-20",
            genres: ["Crime", "Drama"],
            rating: 9.5
        )
        let state = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: profileID,
                    target: .episode(titleID: show.id, seasonNumber: 1, episodeNumber: 1),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true,
                    updatedAt: now.addingTimeInterval(-5000)
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .episode(titleID: show.id, seasonNumber: 1, episodeNumber: 2),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true,
                    updatedAt: now.addingTimeInterval(-1000)
                )
            ],
            library: [Vesper.LibraryItem(profileID: profileID, title: show, addedAt: now.addingTimeInterval(-9000))]
        )
        let catalogMetas = (1...5).map { index in
            cinemetaPreview(id: "tt900\(index)", type: "series", name: "Crime Series \(index)", genres: ["Crime"], rating: 8.2)
        }
        let videos: [[String: Any]] = [
            ["id": "tt0903747:1:1", "season": 1, "episode": 1, "title": "Pilot", "released": "2008-01-20"],
            ["id": "tt0903747:1:2", "season": 1, "episode": 2, "title": "Cat's in the Bag", "released": "2008-01-27"],
            ["id": "tt0903747:2:1", "season": 2, "episode": 1, "title": "Seven Thirty-Seven", "released": "2009-03-08"],
            ["id": "tt0903747:2:2", "season": 2, "episode": 2, "title": "Grilled", "released": "2027-02-01"]
        ]
        MockURLProtocol.setHandler { [self] request in
            let host = request.url.host ?? ""
            if host.contains("cinemeta") {
                let path = request.url.path
                if path.contains("/meta/series/tt0903747") {
                    return self.cinemetaMeta(
                        id: "tt0903747",
                        type: "series",
                        name: "Breaking Bad",
                        genres: ["Crime", "Drama"],
                        rating: 9.5,
                        videos: videos
                    )
                }
                if path.contains("/catalog/") {
                    return self.cinemetaCatalog(catalogMetas)
                }
                return MockURLProtocol.Stub(statusCode: 404, body: Data())
            }
            return MockURLProtocol.Stub(statusCode: 404, body: Data())
        }
        let session = MockURLProtocol.makeSession()
        let service = makeService(store: store, session: session, key: "")
        let refreshCached = await service.refreshShelves(profileID: profileID, state: state, now: now)
        let result = try XCTUnwrap(refreshCached)
        XCTAssertEqual(result.nextUp.count, 1)
        XCTAssertEqual(result.nextUp.first?.seasonNumber, 2)
        XCTAssertEqual(result.nextUp.first?.episodeNumber, 1)
        XCTAssertEqual(result.nextUp.first?.episodeName, "Seven Thirty-Seven")
        XCTAssertEqual(result.nextUp.first?.series.name, "Breaking Bad")
        XCTAssertEqual(result.candidateSource, "cinemeta")

        // Airing info is cached and reused without hitting Cinemeta meta again.
        let airing = await service.loadAiringInfo(
            profileID: profileID,
            titles: [show],
            now: now,
            maxNewFetches: 4
        )
        let key = TitleIdentity(title: show).key
        XCTAssertEqual(airing[key]?.airedEpisodeCount, 3)
        XCTAssertEqual(airing[key]?.nextEpisodeNumber, 2)
    }

    // MARK: - TMDB blocked, as on some home networks

    /// Dune was played from a Cinemeta result and never added to the Library.
    func testTitlePlayedWhileTMDBIsBlockedStillShapesHonestShelves() async throws {
        let (store, _) = try makeStore("blocked")
        let dune = Title(
            tmdbID: CinemetaFallbackClient.fallbackTMDBID(for: "tt1160419"),
            externalIDs: ExternalIDs(imdbID: "tt1160419"),
            name: "Dune", kind: .movie, releaseDate: "2021", genres: ["Action", "Adventure", "Drama"]
        )
        // Known only by its TMDB ID, as a Title opened from a TMDB shelf is.
        let seen = Title(tmdbID: 70160, name: "The Hunger Games", kind: .movie, releaseDate: "2012-03-23", genres: ["Action", "Adventure", "Sci-Fi"])
        var state = ProfileState(watchProgress: [dune, seen].map {
            WatchProgress(profileID: profileID, target: .title(titleID: $0.id), positionSeconds: 99, durationSeconds: 100, updatedAt: now)
        })
        state.rememberWatched(dune)
        state.rememberWatched(seen)

        func preview(_ id: String, _ name: String, _ genres: [String], cast: [String] = []) -> [String: Any] {
            var meta = cinemetaPreview(id: id, type: "movie", name: name, genres: genres, rating: 7.8)
            meta["releaseInfo"] = name == "The Hunger Games" ? "2012" : "2024"
            meta["cast"] = cast
            return meta
        }
        let catalog = [
            preview("tt1", "Dune: Part Two", ["Action", "Adventure", "Drama"], cast: ["Zendaya"]),
            preview("tt2", "The Odyssey", ["Action", "Adventure", "Drama"]),
            preview("tt3", "Gladiator", ["Action", "Adventure", "Drama"]),
            preview("tt4", "Mad Max", ["Action", "Adventure", "Sci-Fi"]),
            preview("tt5", "The Hunger Games", ["Action", "Adventure", "Sci-Fi"]),
            preview("tt6", "Indiana Jones", ["Action", "Adventure"]),
            preview("tt7", "Troy", ["Action", "Adventure", "Drama"]),
            preview("tt8", "Waterworld", ["Action", "Adventure", "Sci-Fi"]),
            preview("tt9", "A Dog's Perfect Christmas", ["Drama"]),
            preview("tt10", "It's a Wonderful Life", ["Drama", "Family", "Fantasy"]),
            preview("tt11", "Elf", ["Adventure", "Comedy", "Family"])
        ]
        MockURLProtocol.setHandler { [self] request in
            if (request.url.host ?? "").contains("tmdb") {
                return MockURLProtocol.Stub(error: URLError(.cannotConnectToHost))
            }
            if request.url.path.contains("/catalog/movie/") { return self.cinemetaCatalog(catalog) }
            if request.url.path.contains("/catalog/") { return self.cinemetaCatalog([]) }
            return MockURLProtocol.Stub(statusCode: 404, body: Data())
        }
        let service = makeService(store: store, session: MockURLProtocol.makeSession(), key: "test-key")
        let refreshed = await service.refreshShelves(profileID: profileID, state: state, now: now)
        let result = try XCTUnwrap(refreshed)

        let becauseOfSeed = result.shelves.flatMap(\.items).filter {
            if case .becauseYouWatched = $0.reason { return true }
            return false
        }
        XCTAssertFalse(becauseOfSeed.isEmpty)
        let names = Set(becauseOfSeed.map(\.title.name))
        XCTAssertTrue(names.isDisjoint(with: ["A Dog's Perfect Christmas", "It's a Wonderful Life", "Elf"]), "\(names)")
        let all = result.shelves.flatMap(\.items).map(\.title.name)
        XCTAssertFalse(all.contains("The Hunger Games"), "Watched under its TMDB ID, so it must not come back from Cinemeta")
        XCTAssertFalse(all.contains("Dune"))

        // Once TMDB is known to be blocked, a second refresh must not wait for it.
        let before = MockURLProtocol.requests.filter { ($0.url.host ?? "").contains("tmdb") }.count
        XCTAssertGreaterThan(before, 0)
        _ = await service.refreshShelves(profileID: profileID, state: state, now: now)
        let after = MockURLProtocol.requests.filter { ($0.url.host ?? "").contains("tmdb") }.count
        XCTAssertEqual(before, after)
    }
}
