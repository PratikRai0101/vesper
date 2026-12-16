import XCTest
@testable import Vesper

final class TMDBClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func makeClient(apiKey: String = "test-key") -> TMDBClient {
        TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: apiKey,
            responseCache: TMDBResponseCache(diskDirectory: nil),
            networkPathObserver: nil
        )
    }

    func testTrendingPopularAndTopRatedMapTitlesAndPaths() async throws {
        MockURLProtocol.setHandler { request in
            switch request.path {
            case "/3/trending/all/week":
                return .json("""
                {"results":[
                  {"id":550,"media_type":"movie","title":"Fight Club","overview":"Club.","poster_path":"/fc.jpg","backdrop_path":"/fc-bg.jpg","release_date":"1999-10-15","vote_average":8.4},
                  {"id":1396,"media_type":"tv","name":"Breaking Bad","overview":"Chemistry.","poster_path":"/bb.jpg","first_air_date":"2008-01-20","vote_average":8.9,"number_of_seasons":5},
                  {"id":999,"media_type":"person","name":"Someone"}
                ]}
                """)
            case "/3/trending/tv/week":
                return .json("""
                {"results":[{"id":1396,"name":"Breaking Bad","first_air_date":"2008-01-20"}]}
                """)
            case "/3/movie/popular":
                return .json("""
                {"results":[{"id":13,"title":"Forrest Gump","release_date":"1994-07-06"}]}
                """)
            case "/3/tv/top_rated":
                return .json("""
                {"results":[{"id":60059,"name":"Better Call Saul"}]}
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = makeClient()
        let trending = try await client.trending(kind: nil, page: 2)
        XCTAssertEqual(trending.count, 2)
        XCTAssertEqual(trending[0].id, "tmdb:550")
        XCTAssertEqual(trending[0].kind, .movie)
        XCTAssertEqual(trending[0].name, "Fight Club")
        XCTAssertEqual(trending[0].posterPath, "/fc.jpg")
        XCTAssertEqual(trending[0].backdropPath, "/fc-bg.jpg")
        XCTAssertEqual(trending[0].releaseDate, "1999-10-15")
        XCTAssertEqual(trending[0].rating ?? 0, 8.4, accuracy: 0.001)
        XCTAssertEqual(trending[1].kind, .series)
        XCTAssertEqual(trending[1].name, "Breaking Bad")
        XCTAssertEqual(trending[1].numberOfSeasons, 5)

        let firstRequest = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(firstRequest.queryValue("api_key"), "test-key")
        XCTAssertEqual(firstRequest.queryValue("page"), "2")
        XCTAssertEqual(firstRequest.queryValue("language"), "en-US")

        let trendingTV = try await client.trending(kind: .series, page: 1)
        XCTAssertEqual(trendingTV.map(\.id), ["tmdb:1396"])
        XCTAssertEqual(MockURLProtocol.requests.last?.path, "/3/trending/tv/week")

        let popular = try await client.popular(kind: .movie, page: 3)
        XCTAssertEqual(popular.map(\.name), ["Forrest Gump"])
        XCTAssertEqual(MockURLProtocol.requests.last?.path, "/3/movie/popular")
        XCTAssertEqual(MockURLProtocol.requests.last?.queryValue("page"), "3")

        let topRated = try await client.topRated(kind: .series, page: 1)
        XCTAssertEqual(topRated.map(\.name), ["Better Call Saul"])
        XCTAssertEqual(MockURLProtocol.requests.last?.path, "/3/tv/top_rated")
    }

    func testSearchFiltersMultiResultsToMoviesAndSeries() async throws {
        MockURLProtocol.setHandler { _ in
            .json("""
            {"results":[
              {"id":550,"media_type":"movie","title":"Fight Club"},
              {"id":1396,"media_type":"tv","name":"Breaking Bad"},
              {"id":42,"media_type":"person","name":"Brad Pitt"}
            ]}
            """)
        }

        let client = makeClient()
        let results = try await client.search(query: "fight club", page: 1)
        XCTAssertEqual(results.map(\.id), ["tmdb:550", "tmdb:1396"])
        XCTAssertEqual(results.map(\.kind), [.movie, .series])

        let request = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(request.path, "/3/search/multi")
        XCTAssertEqual(request.queryValue("query"), "fight club")
        XCTAssertEqual(request.queryValue("page"), "1")
        XCTAssertEqual(request.queryValue("include_adult"), "false")
    }

    func testTitleDetailsReturnsExternalIDsCastLogoTrailerAndSeasons() async throws {
        MockURLProtocol.setHandler { request in
            if request.path == "/3/tv/1396" {
                return .json("""
                {
                  "id": 1396,
                  "name": "Breaking Bad",
                  "overview": "A chemistry teacher.",
                  "poster_path": "/bb.jpg",
                  "backdrop_path": "/bb-bg.jpg",
                  "first_air_date": "2008-01-20",
                  "genres": [{"id":18,"name":"Drama"},{"id":80,"name":"Crime"}],
                  "episode_run_time": [47],
                  "vote_average": 8.9,
                  "number_of_seasons": 5,
                  "external_ids": {"imdb_id": "tt0903747"},
                  "credits": {
                    "cast": [
                      {"id": 2, "name": "Aaron Paul", "character": "Jesse Pinkman", "profile_path": "/ap.jpg", "order": 1},
                      {"id": 1, "name": "Bryan Cranston", "character": "Walter White", "profile_path": "/bc.jpg", "order": 0}
                    ]
                  },
                  "videos": {
                    "results": [
                      {"site": "YouTube", "type": "Teaser", "key": "teaser-key"},
                      {"site": "YouTube", "type": "Trailer", "key": "trailer-key", "official": true},
                      {"site": "Vimeo", "type": "Trailer", "key": "vimeo-key"}
                    ]
                  },
                  "images": {
                    "logos": [
                      {"file_path": "/logo-de.jpg", "iso_639_1": "de", "width": 100, "height": 40},
                      {"file_path": "/logo-en.png", "iso_639_1": "en", "width": 400, "height": 100}
                    ]
                  },
                  "seasons": [
                    {"season_number": 2, "name": "Season 2", "overview": "Two", "poster_path": "/s2.jpg", "air_date": "2009-03-08", "episode_count": 13},
                    {"season_number": 1, "name": "Season 1", "overview": "One", "poster_path": "/s1.jpg", "air_date": "2008-01-20", "episode_count": 7}
                  ]
                }
                """)
            }
            return .json("{}", status: 404)
        }

        let client = makeClient()
        let details = try await client.titleDetails(tmdbID: 1396, kind: .series)
        XCTAssertEqual(details.title.id, "tmdb:1396")
        XCTAssertEqual(details.title.name, "Breaking Bad")
        XCTAssertEqual(details.title.kind, .series)
        XCTAssertEqual(details.title.externalIDs.imdbID, "tt0903747")
        XCTAssertEqual(details.title.genres, ["Drama", "Crime"])
        XCTAssertEqual(details.title.runtimeMinutes, 47)
        XCTAssertEqual(details.title.numberOfSeasons, 5)
        XCTAssertEqual(details.title.logoPath, "/logo-en.png")
        XCTAssertEqual(details.title.trailerYouTubeKey, "trailer-key")
        XCTAssertEqual(details.logoPath, "/logo-en.png")
        XCTAssertEqual(details.trailerYouTubeKey, "trailer-key")
        XCTAssertEqual(details.cast.map(\.name), ["Bryan Cranston", "Aaron Paul"])
        XCTAssertEqual(details.cast.first?.character, "Walter White")
        XCTAssertEqual(details.cast.first?.profilePath, "/bc.jpg")
        XCTAssertEqual(details.seasons.map(\.seasonNumber), [1, 2])
        XCTAssertEqual(details.seasons.first?.episodeCount, 7)

        let request = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(request.path, "/3/tv/1396")
        XCTAssertEqual(
            request.queryValue("append_to_response"),
            "external_ids,credits,videos,images"
        )
    }

    func testSeasonEpisodesMapsEpisodesAndSorts() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.path, "/3/tv/1396/season/1")
            return .json("""
            {"episodes":[
              {"episode_number":2,"season_number":1,"name":"Cat's in the Bag...","overview":"Second.","still_path":"/e2.jpg","air_date":"2008-01-27","runtime":48,"vote_average":8.5},
              {"episode_number":1,"season_number":1,"name":"Pilot","overview":"First.","still_path":"/e1.jpg","air_date":"2008-01-20","runtime":58,"vote_average":8.7}
            ]}
            """)
        }

        let client = makeClient()
        let episodes = try await client.seasonEpisodes(tmdbID: 1396, seasonNumber: 1)
        XCTAssertEqual(episodes.map(\.id), ["tmdb:1396:s1e1", "tmdb:1396:s1e2"])
        XCTAssertEqual(episodes.first?.name, "Pilot")
        XCTAssertEqual(episodes.first?.titleID, "tmdb:1396")
        XCTAssertEqual(episodes.first?.seasonNumber, 1)
        XCTAssertEqual(episodes.first?.episodeNumber, 1)
        XCTAssertEqual(episodes.first?.stillPath, "/e1.jpg")
        XCTAssertEqual(episodes.first?.runtimeMinutes, 58)
        XCTAssertEqual(episodes.first?.rating ?? 0, 8.7, accuracy: 0.001)
    }

    func testResolveExternalIDMapsIMDbToCanonicalTMDBTitle() async throws {
        MockURLProtocol.setHandler { request in
            switch request.path {
            case "/3/find/tt0903747":
                return .json("""
                {"movie_results":[],"tv_results":[{"id":1396,"name":"Breaking Bad","first_air_date":"2008-01-20","poster_path":"/bb.jpg"}],"person_results":[]}
                """)
            case "/3/find/tt0137523":
                return .json("""
                {"movie_results":[{"id":550,"title":"Fight Club","release_date":"1999-10-15"}],"tv_results":[]}
                """)
            default:
                return .json("""
                {"movie_results":[],"tv_results":[],"person_results":[]}
                """)
            }
        }

        let client = makeClient()
        let series = try await client.resolveExternalID(imdbID: "tt0903747")
        XCTAssertEqual(series?.tmdbID, 1396)
        XCTAssertEqual(series?.kind, .series)
        XCTAssertEqual(series?.imdbID, "tt0903747")
        XCTAssertEqual(series?.name, "Breaking Bad")
        XCTAssertEqual(MockURLProtocol.requests.last?.queryValue("external_source"), "imdb_id")

        let movie = try await client.resolveExternalID(imdbID: "tt0137523")
        XCTAssertEqual(movie?.tmdbID, 550)
        XCTAssertEqual(movie?.kind, .movie)
        XCTAssertEqual(movie?.imdbID, "tt0137523")

        let missing = try await client.resolveExternalID(imdbID: "tt9999999")
        XCTAssertNil(missing)
    }

    func testDynamicAPIKeyProviderAndMissingKeyAndHTTPFailure() async throws {
        final class KeyBox {
            var key: String
            init(_ key: String) { self.key = key }
        }
        let box = KeyBox("first-key")
        let session = MockURLProtocol.makeSession()
        let dynamicClient = TMDBClient(
            session: session,
            apiKeyProvider: { box.key },
            responseCache: TMDBResponseCache(diskDirectory: nil),
            networkPathObserver: nil
        )

        MockURLProtocol.setHandler { _ in
            .json("{\"results\":[]}")
        }
        _ = try await dynamicClient.trending(kind: .movie)
        XCTAssertEqual(MockURLProtocol.requests.last?.queryValue("api_key"), "first-key")
        box.key = "second-key"
        _ = try await dynamicClient.popular(kind: .movie)
        XCTAssertEqual(MockURLProtocol.requests.last?.queryValue("api_key"), "second-key")

        MockURLProtocol.setHandler { _ in
            .json(
                #"{"success":false,"status_code":7,"status_message":"Invalid API key"}"#,
                status: 401
            )
        }
        do {
            _ = try await dynamicClient.topRated(kind: .movie)
            XCTFail("Expected HTTP failure")
        } catch let error as TMDBError {
            XCTAssertEqual(error, .httpStatus(401))
            XCTAssertFalse(error.localizedDescription.contains("second-key"))
        }

        MockURLProtocol.reset()
        let missingKeyClient = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "",
            responseCache: TMDBResponseCache(diskDirectory: nil),
            networkPathObserver: nil
        )
        do {
            _ = try await missingKeyClient.trending(kind: nil)
            XCTFail("Expected missing API key failure")
        } catch let error as TMDBError {
            XCTAssertEqual(error, .missingAPIKey)
        }
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
    }

    func testImageURLHelpersBuildExpectedURLs() {
        XCTAssertEqual(
            TMDBImageURL.poster("/poster.jpg")?.absoluteString,
            "https://image.tmdb.org/t/p/w500/poster.jpg"
        )
        XCTAssertEqual(
            TMDBImageURL.poster("poster.jpg", size: "w342")?.absoluteString,
            "https://image.tmdb.org/t/p/w342/poster.jpg"
        )
        XCTAssertEqual(
            TMDBImageURL.backdrop("/backdrop.jpg")?.absoluteString,
            "https://image.tmdb.org/t/p/w780/backdrop.jpg"
        )
        XCTAssertEqual(
            TMDBImageURL.still("/still.jpg")?.absoluteString,
            "https://image.tmdb.org/t/p/w300/still.jpg"
        )
        XCTAssertEqual(
            TMDBImageURL.logo("/logo.png")?.absoluteString,
            "https://image.tmdb.org/t/p/w500/logo.png"
        )
        XCTAssertEqual(
            TMDBImageURL.profile("/face.jpg")?.absoluteString,
            "https://image.tmdb.org/t/p/w185/face.jpg"
        )
        XCTAssertNil(TMDBImageURL.poster(nil))
        XCTAssertNil(TMDBImageURL.poster(""))
    }
}
