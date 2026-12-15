import XCTest
@testable import Vesper

final class SyncTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func makeSession() -> URLSession {
        MockURLProtocol.makeSession()
    }

    // MARK: - Trakt

    func testTraktDeviceCodePollRefresh() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url.path {
            case "/oauth/device/code":
                XCTAssertEqual(request.method, "POST")
                XCTAssertEqual(request.header("trakt-api-key"), "trakt-client")
                XCTAssertEqual(request.header("trakt-api-version"), "2")
                XCTAssertEqual(request.jsonObject?["client_id"] as? String, "trakt-client")
                return .json("""
                {
                  "device_code": "dev-code",
                  "user_code": "ABCD-1234",
                  "verification_url": "https://trakt.tv/activate",
                  "expires_in": 600,
                  "interval": 5
                }
                """)
            default:
                return .json("{}", status: 404)
            }
        }
        let client = TraktClient(
            clientID: "trakt-client",
            clientSecret: "trakt-secret",
            session: makeSession()
        )
        let deviceCode = try await client.requestDeviceCode()
        XCTAssertEqual(deviceCode.deviceCode, "dev-code")
        XCTAssertEqual(deviceCode.userCode, "ABCD-1234")
        XCTAssertEqual(deviceCode.verificationURL?.absoluteString, "https://trakt.tv/activate")
        XCTAssertEqual(deviceCode.expiresIn, 600)
        XCTAssertEqual(deviceCode.interval, 5)

        func setPollHandler(_ stub: MockURLProtocol.Stub) {
            MockURLProtocol.setHandler { request in
                XCTAssertEqual(request.url.path, "/oauth/device/token")
                XCTAssertEqual(request.header("trakt-api-key"), "trakt-client")
                let body = try XCTUnwrap(request.jsonObject)
                XCTAssertEqual(body["code"] as? String, "dev-code")
                XCTAssertEqual(body["client_id"] as? String, "trakt-client")
                XCTAssertEqual(body["client_secret"] as? String, "trakt-secret")
                return stub
            }
        }

        setPollHandler(.json("{\"error\":\"authorization_pending\"}", status: 400))
        if case .pending = try await client.pollDeviceToken(deviceCode: "dev-code") {
        } else {
            XCTFail("Expected pending")
        }

        setPollHandler(.json("{\"error\":\"slow_down\"}", status: 400))
        if case .slowDown = try await client.pollDeviceToken(deviceCode: "dev-code") {
        } else {
            XCTFail("Expected slowDown")
        }

        setPollHandler(.json("{\"error\":\"expired_token\"}", status: 400))
        if case .expired = try await client.pollDeviceToken(deviceCode: "dev-code") {
        } else {
            XCTFail("Expected expired")
        }

        setPollHandler(.json("{\"error\":\"access_denied\"}", status: 400))
        if case .denied = try await client.pollDeviceToken(deviceCode: "dev-code") {
        } else {
            XCTFail("Expected denied")
        }

        setPollHandler(.json("""
        {
          "access_token": "trakt-access",
          "token_type": "bearer",
          "expires_in": 3600,
          "refresh_token": "trakt-refresh",
          "created_at": 1700000000
        }
        """))
        guard case .authorized(let credentials) = try await client.pollDeviceToken(deviceCode: "dev-code") else {
            XCTFail("Expected authorized credentials")
            return
        }
        XCTAssertEqual(credentials.accessToken, "trakt-access")
        XCTAssertEqual(credentials.refreshToken, "trakt-refresh")
        XCTAssertEqual(credentials.expiresAt, Date(timeIntervalSince1970: 1_700_003_600))

        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.path, "/oauth/token")
            let body = try XCTUnwrap(request.jsonObject)
            XCTAssertEqual(body["grant_type"] as? String, "refresh_token")
            XCTAssertEqual(body["refresh_token"] as? String, "old-refresh")
            XCTAssertEqual(body["client_id"] as? String, "trakt-client")
            XCTAssertEqual(body["client_secret"] as? String, "trakt-secret")
            return .json("""
            {
              "access_token": "new-access",
              "refresh_token": "new-refresh",
              "expires_in": 7200,
              "created_at": 1700000000
            }
            """)
        }
        let refreshed = try await client.refreshToken("old-refresh")
        XCTAssertEqual(refreshed.accessToken, "new-access")
        XCTAssertEqual(refreshed.refreshToken, "new-refresh")
        XCTAssertEqual(refreshed.expiresAt, Date(timeIntervalSince1970: 1_700_007_200))
    }

    func testTraktScrobblePlaybackAndWatchlistRequests() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.header("trakt-api-key"), "trakt-client")
            XCTAssertEqual(request.header("trakt-api-version"), "2")
            XCTAssertEqual(request.header("Authorization"), "Bearer trakt-token")
            switch (request.method, request.url.path) {
            case ("POST", "/scrobble/start"):
                let body = try XCTUnwrap(request.jsonObject)
                XCTAssertEqual(body["progress"] as? Double ?? 0, 42.5, accuracy: 0.001)
                let movie = try XCTUnwrap(body["movie"] as? [String: Any])
                let ids = try XCTUnwrap(movie["ids"] as? [String: Any])
                XCTAssertEqual(ids["tmdb"] as? Int, 550)
                XCTAssertEqual(ids["imdb"] as? String, "tt0137523")
                return .json("{}", status: 201)
            case ("POST", "/scrobble/stop"):
                let body = try XCTUnwrap(request.jsonObject)
                XCTAssertEqual(body["progress"] as? Double ?? 0, 100, accuracy: 0.001)
                let show = try XCTUnwrap(body["show"] as? [String: Any])
                let ids = try XCTUnwrap(show["ids"] as? [String: Any])
                XCTAssertEqual(ids["tmdb"] as? Int, 1396)
                XCTAssertEqual(ids["imdb"] as? String, "tt0903747")
                XCTAssertEqual(show["title"] as? String, "Breaking Bad")
                XCTAssertEqual(show["year"] as? Int, 2008)
                let episode = try XCTUnwrap(body["episode"] as? [String: Any])
                XCTAssertEqual(episode["season"] as? Int, 1)
                XCTAssertEqual(episode["number"] as? Int, 2)
                return .json("{}", status: 201)
            case ("GET", "/sync/playback"):
                return .json("""
                [
                  {
                    "progress": 35.5,
                    "paused_at": "2024-01-01T20:00:00.000Z",
                    "type": "movie",
                    "movie": {"ids": {"tmdb": 550, "imdb": "tt0137523"}}
                  },
                  {
                    "progress": 60,
                    "paused_at": "2024-02-02T10:30:00Z",
                    "type": "episode",
                    "show": {"ids": {"tmdb": 1396}},
                    "episode": {"season": 2, "number": 3, "ids": {"tmdb": 999}}
                  }
                ]
                """)
            case ("GET", "/sync/watchlist"):
                return .json("""
                [
                  {"type":"movie","movie":{"title":"Fight Club","year":1999,"ids":{"tmdb":550,"imdb":"tt0137523"}}},
                  {"type":"show","show":{"title":"Breaking Bad","year":2008,"ids":{"tmdb":1396,"imdb":"tt0903747"}}}
                ]
                """)
            case ("POST", "/sync/watchlist"):
                let body = try XCTUnwrap(request.jsonObject)
                let shows = try XCTUnwrap(body["shows"] as? [[String: Any]])
                let ids = try XCTUnwrap(shows.first?["ids"] as? [String: Any])
                XCTAssertEqual(ids["tmdb"] as? Int, 1396)
                return .json("{}", status: 201)
            case ("POST", "/sync/watchlist/remove"):
                let body = try XCTUnwrap(request.jsonObject)
                let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
                let ids = try XCTUnwrap(movies.first?["ids"] as? [String: Any])
                XCTAssertEqual(ids["tmdb"] as? Int, 550)
                return .json("{}", status: 200)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = TraktClient(
            clientID: "trakt-client",
            clientSecret: "trakt-secret",
            session: makeSession()
        )
        let fightClub = Title(
            tmdbID: 550,
            externalIDs: ExternalIDs(imdbID: "tt0137523"),
            name: "Fight Club",
            kind: .movie,
            releaseDate: "1999-10-15"
        )
        try await client.scrobble(
            action: .start,
            target: .title(titleID: "tmdb:550"),
            progress: 42.5,
            accessToken: "trakt-token",
            title: fightClub
        )
        try await client.scrobble(
            action: .stop,
            target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 2),
            progress: 150,
            accessToken: "trakt-token",
            title: Title(
                tmdbID: 1396,
                externalIDs: ExternalIDs(imdbID: "tt0903747"),
                name: "Breaking Bad",
                kind: .series,
                releaseDate: "2008-01-20"
            )
        )

        let playback = try await client.fetchPlaybackProgress(accessToken: "trakt-token")
        XCTAssertEqual(playback.count, 2)
        XCTAssertEqual(playback[0].target, .title(titleID: "tmdb:550"))
        XCTAssertEqual(playback[0].progressPercent, 35.5, accuracy: 0.001)
        XCTAssertEqual(playback[0].updatedAt, ISO8601DateFormatter.vesperFractional.date(from: "2024-01-01T20:00:00.000Z"))
        XCTAssertEqual(
            playback[1].target,
            .episode(titleID: "tmdb:1396", seasonNumber: 2, episodeNumber: 3)
        )
        XCTAssertEqual(playback[1].progressPercent, 60, accuracy: 0.001)

        let watchlist = try await client.fetchWatchlist(accessToken: "trakt-token")
        XCTAssertEqual(watchlist.map(\.id), ["tmdb:550", "tmdb:1396"])
        XCTAssertEqual(watchlist[0].kind, .movie)
        XCTAssertEqual(watchlist[0].imdbID, "tt0137523")
        XCTAssertEqual(watchlist[1].kind, .series)
        XCTAssertEqual(watchlist[1].name, "Breaking Bad")

        let breakingBad = Title(
            tmdbID: 1396,
            externalIDs: ExternalIDs(imdbID: "tt0903747"),
            name: "Breaking Bad",
            kind: .series,
            releaseDate: "2008-01-20"
        )
        try await client.addToWatchlist(title: breakingBad, accessToken: "trakt-token")
        try await client.removeFromWatchlist(title: fightClub, accessToken: "trakt-token")
    }

    // MARK: - Simkl

    func testSimklPinFlowScrobbleAndWatchlist() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.queryValue("client_id"), "simkl-client")
            XCTAssertEqual(request.queryValue("app-name"), "vesper")
            XCTAssertEqual(request.queryValue("app-version"), "1.0")
            XCTAssertEqual(request.header("simkl-api-key"), "simkl-client")
            XCTAssertEqual(request.header("User-Agent"), "vesper/1.0")
            switch (request.method, request.url.path) {
            case ("GET", "/oauth/pin"):
                return .json("""
                {
                  "result": "OK",
                  "device_code": "ABC123",
                  "user_code": "ABC123",
                  "verification_uri": "https://simkl.com/pin",
                  "expires_in": 900,
                  "interval": 5
                }
                """)
            case ("GET", "/oauth/pin/ABC123"):
                if MockURLProtocol.requests.count <= 3 {
                    return .json("{\"result\":\"KO\",\"message\":\"Authorization pending\"}")
                }
                return .json("{\"result\":\"OK\",\"access_token\":\"simkl-token\"}")
            case ("POST", "/scrobble/start"):
                XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
                let body = try XCTUnwrap(request.jsonObject)
                XCTAssertEqual(body["progress"] as? Double ?? 0, 25, accuracy: 0.001)
                let movie = try XCTUnwrap(body["movie"] as? [String: Any])
                XCTAssertEqual(movie["title"] as? String, "Fight Club")
                XCTAssertEqual(movie["year"] as? Int, 1999)
                let ids = try XCTUnwrap(movie["ids"] as? [String: Any])
                XCTAssertEqual(ids["tmdb"] as? String, "550")
                XCTAssertEqual(ids["imdb"] as? String, "tt0137523")
                return .json("{}", status: 201)
            case ("POST", "/scrobble/pause"):
                XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
                let body = try XCTUnwrap(request.jsonObject)
                XCTAssertEqual(body["progress"] as? Double ?? 0, 50, accuracy: 0.001)
                let show = try XCTUnwrap(body["show"] as? [String: Any])
                XCTAssertEqual((show["ids"] as? [String: Any])?["tmdb"] as? String, "1396")
                let episode = try XCTUnwrap(body["episode"] as? [String: Any])
                XCTAssertEqual(episode["season"] as? Int, 2)
                XCTAssertEqual(episode["number"] as? Int, 3)
                return .json("{}")
            case ("POST", "/sync/add-to-list"):
                XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
                let body = try XCTUnwrap(request.jsonObject)
                let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
                XCTAssertEqual(movies.first?["to"] as? String, "plantowatch")
                let ids = try XCTUnwrap(movies.first?["ids"] as? [String: Any])
                XCTAssertEqual(ids["tmdb"] as? String, "550")
                XCTAssertEqual(movies.first?["title"] as? String, "Fight Club")
                return .json("{}", status: 201)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = SimklClient(clientID: "simkl-client", session: makeSession())
        let pin = try await client.requestPin()
        XCTAssertEqual(pin.userCode, "ABC123")
        XCTAssertEqual(pin.verificationURL?.absoluteString, "https://simkl.com/pin")
        XCTAssertEqual(pin.expiresIn, 900)
        XCTAssertEqual(pin.interval, 5)

        // Requests count: 1 = requestPin, then 2+ are pollPin calls.
        if case .pending = try await client.pollPin(userCode: "ABC123") {
        } else {
            XCTFail("Expected pending")
        }
        if case .pending = try await client.pollPin(userCode: "ABC123") {
        } else {
            XCTFail("Expected pending again")
        }
        if case .authorized(let credentials) = try await client.pollPin(userCode: "ABC123") {
            XCTAssertEqual(credentials.accessToken, "simkl-token")
        } else {
            XCTFail("Expected authorized")
        }

        let fightClub = Title(
            tmdbID: 550,
            externalIDs: ExternalIDs(imdbID: "tt0137523"),
            name: "Fight Club",
            kind: .movie,
            releaseDate: "1999-10-15"
        )
        try await client.scrobble(
            action: .start,
            target: .title(titleID: "tmdb:550"),
            progress: 25,
            accessToken: "simkl-token",
            title: fightClub
        )
        try await client.scrobble(
            action: .pause,
            target: .episode(titleID: "tmdb:1396", seasonNumber: 2, episodeNumber: 3),
            progress: 50,
            accessToken: "simkl-token",
            title: Title(tmdbID: 1396, name: "Breaking Bad", kind: .series)
        )
        try await client.addToWatchlist(title: fightClub, accessToken: "simkl-token")
    }

    func testSimklPinAuthorizedAndExpiredResponses() async throws {
        MockURLProtocol.setHandler { request in
            if request.url.path == "/oauth/pin/OKCODE" {
                return .json("{\"result\":\"OK\",\"access_token\":\"authorized-token\"}")
            }
            if request.url.path == "/oauth/pin/GONECODE" {
                return .json("{\"result\":\"OK\",\"device_code\":\"NEW\",\"user_code\":\"NEWCODE\"}")
            }
            return .json("{}", status: 404)
        }
        let client = SimklClient(clientID: "simkl-client", session: makeSession())
        if case .authorized(let credentials) = try await client.pollPin(userCode: "OKCODE") {
            XCTAssertEqual(credentials.accessToken, "authorized-token")
        } else {
            XCTFail("Expected authorized")
        }
        if case .expired = try await client.pollPin(userCode: "GONECODE") {
        } else {
            XCTFail("Expected expired")
        }
    }

    func testSimklFetchAllItemsSyncHistoryAndAddToWatchlist() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
            XCTAssertEqual(request.queryValue("client_id"), "simkl-client")
            switch (request.method, request.url.path) {
            case ("GET", "/sync/all-items"):
                XCTAssertEqual(request.queryValue("extended"), "full")
                XCTAssertEqual(request.queryValue("episode_watched_at"), "yes")
                return .json("""
                {
                  "movies": [
                    {
                      "status": "completed",
                      "last_watched_at": "2024-01-01T20:00:00Z",
                      "movie": {"title": "Fight Club", "year": 1999, "ids": {"tmdb": "550", "imdb": "tt0137523"}}
                    }
                  ],
                  "shows": [
                    {
                      "status": "plantowatch",
                      "added_to_watchlist_at": "2024-01-02T10:00:00Z",
                      "show": {"title": "Breaking Bad", "year": 2008, "ids": {"tmdb": "1396", "imdb": "tt0903747"}},
                      "seasons": [
                        {"number": 1, "episodes": [{"number": 1, "watched_at": "2024-01-03T12:00:00Z"}, {"number": 2}]}
                      ]
                    }
                  ],
                  "anime": [
                    {
                      "status": "completed",
                      "show": {"title": "Cowboy Bebop", "ids": {"tmdb": "30991", "mal": "1"}}
                    }
                  ]
                }
                """)
            case ("POST", "/sync/history"):
                let body = try XCTUnwrap(request.jsonObject)
                let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
                XCTAssertEqual((movies.first?["ids"] as? [String: Any])?["tmdb"] as? String, "550")
                XCTAssertEqual((movies.first?["ids"] as? [String: Any])?["imdb"] as? String, "tt0137523")
                XCTAssertEqual(movies.first?["title"] as? String, "Fight Club")
                XCTAssertEqual(movies.first?["year"] as? Int, 1999)
                XCTAssertEqual(movies.first?["watched_at"] as? String, "2023-11-14T22:13:20Z")
                let shows = try XCTUnwrap(body["shows"] as? [[String: Any]])
                let show = try XCTUnwrap(shows.first)
                XCTAssertEqual((show["ids"] as? [String: Any])?["tmdb"] as? String, "1396")
                let seasons = try XCTUnwrap(show["seasons"] as? [[String: Any]])
                XCTAssertEqual(seasons.first?["number"] as? Int, 1)
                let episodes = try XCTUnwrap(seasons.first?["episodes"] as? [[String: Any]])
                XCTAssertEqual(episodes.first?["number"] as? Int, 2)
                XCTAssertEqual(episodes.first?["watched_at"] as? String, "2023-11-14T22:13:20Z")
                return .json("{}")
            case ("POST", "/sync/add-to-list"):
                let body = try XCTUnwrap(request.jsonObject)
                let shows = try XCTUnwrap(body["shows"] as? [[String: Any]])
                XCTAssertEqual(shows.first?["to"] as? String, "plantowatch")
                XCTAssertEqual((shows.first?["ids"] as? [String: Any])?["tmdb"] as? String, "1396")
                return .json("{}", status: 201)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = SimklClient(clientID: "simkl-client", session: makeSession())
        let items = try await client.fetchAllItems(accessToken: "simkl-token")
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0].title.id, "tmdb:550")
        XCTAssertEqual(items[0].title.kind, .movie)
        XCTAssertEqual(items[0].status, "completed")
        XCTAssertEqual(items[1].title.id, "tmdb:1396")
        XCTAssertEqual(items[1].status, "plantowatch")
        XCTAssertEqual(items[1].watchedEpisodes.count, 1)
        XCTAssertEqual(items[1].watchedEpisodes.first?.seasonNumber, 1)
        XCTAssertEqual(items[1].watchedEpisodes.first?.episodeNumber, 1)
        XCTAssertEqual(items[2].title.malID, 1)
        XCTAssertEqual(items[2].title.kind, .series)

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let fightClub = Title(
            tmdbID: 550,
            externalIDs: ExternalIDs(imdbID: "tt0137523"),
            name: "Fight Club",
            kind: .movie,
            releaseDate: "1999-10-15"
        )
        let breakingBad = Title(
            tmdbID: 1396,
            externalIDs: ExternalIDs(imdbID: "tt0903747"),
            name: "Breaking Bad",
            kind: .series,
            releaseDate: "2008-01-20"
        )
        let completedMovie = WatchProgress(
            profileID: UUID(),
            target: .title(titleID: "tmdb:550"),
            positionSeconds: 100,
            durationSeconds: 100,
            isCompleted: true,
            updatedAt: date
        )
        let completedEpisode = WatchProgress(
            profileID: UUID(),
            target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 2),
            positionSeconds: 100,
            durationSeconds: 100,
            isCompleted: true,
            updatedAt: date
        )
        let partial = WatchProgress(
            profileID: UUID(),
            target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 3),
            positionSeconds: 10,
            durationSeconds: 100,
            isCompleted: false,
            updatedAt: date
        )
        try await client.syncHistory(
            accessToken: "simkl-token",
            watchProgress: [completedMovie, completedEpisode, partial],
            titlesByID: ["tmdb:550": fightClub, "tmdb:1396": breakingBad]
        )
        try await client.addToWatchlist(title: breakingBad, accessToken: "simkl-token")
    }

    // MARK: - SyncCoordinator

    @MainActor
    private func makeProfileManager(_ label: String) async throws -> (ProfileManager, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperSync-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manager = ProfileManager(store: LocalStore(baseDirectory: directory))
        try await manager.bootstrap()
        return (manager, directory)
    }

    @MainActor
    func testSyncCoordinatorMergesTraktPerProfileAndSkipsUnsignedProfiles() async throws {
        let (manager, directory) = try await makeProfileManager("trakt")
        defer { try? FileManager.default.removeItem(at: directory) }

        let main = try XCTUnwrap(manager.activeProfile)
        let kids = try await manager.createProfile(name: "Kids")
        try await manager.addToLibrary(Title(tmdbID: 550, externalIDs: ExternalIDs(imdbID: "tt0137523"), name: "Fight Club", kind: .movie))
        try await manager.addToLibrary(Title(tmdbID: 438631, name: "Dune", kind: .movie))

        var updatedMain = main
        updatedMain.traktCredentials = TrackerCredentials(accessToken: "trakt-token")
        try await manager.updateProfile(updatedMain)

        let future = Date(timeIntervalSince1970: 2_000_000_000)
        let past = Date(timeIntervalSince1970: 1_600_000_000)
        try await manager.upsertWatchProgress(
            WatchProgress(
                profileID: main.id,
                target: .title(titleID: "tmdb:550"),
                positionSeconds: 2400,
                durationSeconds: 4800,
                isCompleted: false,
                updatedAt: future
            )
        )
        try await manager.upsertWatchProgress(
            WatchProgress(
                profileID: main.id,
                target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 1),
                positionSeconds: 100,
                durationSeconds: 3000,
                isCompleted: false,
                updatedAt: past
            )
        )
        // Kids has isolated local state that must never be touched by Main's sync.
        try await manager.upsertWatchProgress(
            WatchProgress(
                profileID: kids.id,
                target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 1),
                positionSeconds: 777,
                durationSeconds: 3000,
                isCompleted: false,
                updatedAt: past
            )
        )

        MockURLProtocol.setHandler { request in
            switch (request.method, request.url.path) {
            case ("GET", "/sync/playback"):
                XCTAssertEqual(request.header("Authorization"), "Bearer trakt-token")
                return .json("""
                [
                  {
                    "progress": 10,
                    "paused_at": "2025-01-01T00:00:00Z",
                    "movie": {"ids": {"tmdb": 550}}
                  },
                  {
                    "progress": 50,
                    "paused_at": "2024-01-01T00:00:00Z",
                    "show": {"ids": {"tmdb": 1396}},
                    "episode": {"season": 1, "number": 1}
                  },
                  {
                    "progress": 25,
                    "paused_at": "2024-02-01T00:00:00Z",
                    "show": {"ids": {"tmdb": 1396}},
                    "episode": {"season": 1, "number": 2}
                  }
                ]
                """)
            case ("GET", "/sync/watchlist"):
                return .json("""
                [
                  {"type":"movie","movie":{"title":"Fight Club","ids":{"tmdb":550,"imdb":"tt0137523"}}},
                  {"type":"show","show":{"title":"Breaking Bad","ids":{"tmdb":1396,"imdb":"tt0903747"}}}
                ]
                """)
            case ("POST", "/scrobble/pause"):
                let body = try XCTUnwrap(request.jsonObject)
                let ids = (body["movie"] as? [String: Any])?["ids"] as? [String: Any]
                XCTAssertEqual(ids?["tmdb"] as? Int, 550)
                XCTAssertEqual(body["progress"] as? Double ?? 0, 50, accuracy: 0.001)
                return .json("{}", status: 201)
            case ("POST", "/sync/watchlist"):
                let body = try XCTUnwrap(request.jsonObject)
                let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
                XCTAssertEqual((movies.first?["ids"] as? [String: Any])?["tmdb"] as? Int, 438631)
                return .json("{}", status: 201)
            default:
                return .json("{}", status: 404)
            }
        }

        let coordinator = SyncCoordinator(
            traktClient: TraktClient(
                clientID: "trakt-client",
                clientSecret: "trakt-secret",
                session: makeSession()
            ),
            simklClient: SimklClient(clientID: "simkl-client", session: makeSession())
        )
        let summary = try await coordinator.syncActiveProfile(using: manager)
        XCTAssertEqual(summary.profileID, main.id)
        XCTAssertTrue(summary.syncedTrakt)
        XCTAssertFalse(summary.syncedSimkl)
        XCTAssertEqual(summary.mergedWatchProgressCount, 2)
        XCTAssertEqual(summary.mergedLibraryCount, 1)
        XCTAssertTrue(summary.errors.isEmpty)

        let mainProgress = manager.watchProgress(for: main.id)
        let movieProgress = try XCTUnwrap(mainProgress.first(where: { $0.target == .title(titleID: "tmdb:550") }))
        XCTAssertEqual(movieProgress.positionSeconds, 2400, accuracy: 0.001)
        XCTAssertEqual(movieProgress.updatedAt, future)

        let episode1 = try XCTUnwrap(
            mainProgress.first(where: {
                $0.target == .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 1)
            })
        )
        XCTAssertEqual(episode1.positionSeconds, 1500, accuracy: 0.001)
        XCTAssertEqual(episode1.durationSeconds, 3000, accuracy: 0.001)
        XCTAssertEqual(episode1.updatedAt, ISO8601DateFormatter.vesperPlain.date(from: "2024-01-01T00:00:00Z"))

        let episode2 = try XCTUnwrap(
            mainProgress.first(where: {
                $0.target == .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 2)
            })
        )
        XCTAssertEqual(episode2.positionSeconds, 25, accuracy: 0.001)
        XCTAssertEqual(episode2.durationSeconds, 100, accuracy: 0.001)
        XCTAssertFalse(episode2.isCompleted)

        let mainLibraryIDs = Set(manager.library(for: main.id).map(\.title.id))
        XCTAssertEqual(mainLibraryIDs, ["tmdb:550", "tmdb:438631", "tmdb:1396"])
        let kidsLibrary = manager.library(for: kids.id)
        XCTAssertTrue(kidsLibrary.isEmpty)
        let kidsProgress = manager.watchProgress(for: kids.id)
        XCTAssertEqual(kidsProgress.count, 1)
        XCTAssertEqual(try XCTUnwrap(kidsProgress.first).positionSeconds, 777, accuracy: 0.001)

        let storedMain = try XCTUnwrap(manager.profiles.first(where: { $0.id == main.id }))
        XCTAssertNotNil(storedMain.lastSyncedAt)

        let requestsBefore = MockURLProtocol.requestCount
        try await manager.switchProfile(to: kids.id)
        let kidsSummary = try await coordinator.syncActiveProfile(using: manager)
        XCTAssertEqual(kidsSummary.profileID, kids.id)
        XCTAssertFalse(kidsSummary.syncedTrakt)
        XCTAssertFalse(kidsSummary.syncedSimkl)
        XCTAssertEqual(kidsSummary.mergedWatchProgressCount, 0)
        XCTAssertEqual(kidsSummary.mergedLibraryCount, 0)
        XCTAssertTrue(kidsSummary.errors.isEmpty)
        XCTAssertEqual(MockURLProtocol.requestCount, requestsBefore)
    }

    @MainActor
    func testSyncCoordinatorSimklMergesProgressLibraryAndPushesHistory() async throws {
        let (manager, directory) = try await makeProfileManager("simkl")
        defer { try? FileManager.default.removeItem(at: directory) }

        let main = try XCTUnwrap(manager.activeProfile)
        var updatedMain = main
        updatedMain.simklCredentials = TrackerCredentials(accessToken: "simkl-token")
        try await manager.updateProfile(updatedMain)

        try await manager.addToLibrary(Title(tmdbID: 438631, name: "Dune", kind: .movie))

        // Older local episode is replaced by newer Simkl watched_at.
        let older = Date(timeIntervalSince1970: 1_600_000_000)
        try await manager.upsertWatchProgress(
            WatchProgress(
                profileID: main.id,
                target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 1),
                positionSeconds: 0,
                durationSeconds: 0,
                isCompleted: true,
                updatedAt: older
            )
        )
        // Newer local completed episode should be pushed through sync/history.
        let newer = Date(timeIntervalSince1970: 1_750_000_000)
        try await manager.upsertWatchProgress(
            WatchProgress(
                profileID: main.id,
                target: .episode(titleID: "tmdb:1396", seasonNumber: 2, episodeNumber: 1),
                positionSeconds: 0,
                durationSeconds: 0,
                isCompleted: true,
                updatedAt: newer
            )
        )

        MockURLProtocol.setHandler { request in
            switch (request.method, request.url.path) {
            case ("GET", "/sync/all-items"):
                XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
                return .json("""
                {
                  "movies": [
                    {
                      "status": "completed",
                      "last_watched_at": "2024-01-05T20:00:00Z",
                      "movie": {"title": "Fight Club", "year": 1999, "ids": {"tmdb": "550", "imdb": "tt0137523"}}
                    }
                  ],
                  "shows": [
                    {
                      "status": "plantowatch",
                      "added_to_watchlist_at": "2024-01-02T10:00:00Z",
                      "show": {"title": "Breaking Bad", "year": 2008, "ids": {"tmdb": "1396", "imdb": "tt0903747"}},
                      "seasons": [
                        {"number": 1, "episodes": [{"number": 1, "watched_at": "2024-01-03T12:00:00Z"}]}
                      ]
                    }
                  ]
                }
                """)
            case ("POST", "/sync/history"):
                XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
                let body = try XCTUnwrap(request.jsonObject)
                let shows = try XCTUnwrap(body["shows"] as? [[String: Any]])
                let show = try XCTUnwrap(shows.first)
                XCTAssertEqual((show["ids"] as? [String: Any])?["tmdb"] as? String, "1396")
                let seasons = try XCTUnwrap(show["seasons"] as? [[String: Any]])
                XCTAssertEqual(seasons.first?["number"] as? Int, 2)
                let episodes = try XCTUnwrap(seasons.first?["episodes"] as? [[String: Any]])
                XCTAssertEqual(episodes.first?["number"] as? Int, 1)
                XCTAssertNil(body["movies"])
                return .json("{}")
            case ("POST", "/sync/add-to-list"):
                XCTAssertEqual(request.header("Authorization"), "Bearer simkl-token")
                let body = try XCTUnwrap(request.jsonObject)
                let movies = try XCTUnwrap(body["movies"] as? [[String: Any]])
                XCTAssertEqual(movies.first?["to"] as? String, "plantowatch")
                XCTAssertEqual((movies.first?["ids"] as? [String: Any])?["tmdb"] as? String, "438631")
                return .json("{}", status: 201)
            case ("POST", "/scrobble/pause"):
                return .json("{}")
            default:
                return .json("{}", status: 404)
            }
        }

        let coordinator = SyncCoordinator(
            traktClient: nil,
            simklClient: SimklClient(clientID: "simkl-client", session: makeSession())
        )
        let summary = try await coordinator.syncActiveProfile(using: manager)
        XCTAssertTrue(summary.syncedSimkl)
        XCTAssertFalse(summary.syncedTrakt)
        XCTAssertEqual(summary.mergedWatchProgressCount, 2)
        XCTAssertEqual(summary.mergedLibraryCount, 1)
        XCTAssertTrue(summary.errors.isEmpty)

        let progress = manager.watchProgress(for: main.id)
        XCTAssertEqual(progress.count, 3)
        let episode1 = try XCTUnwrap(
            progress.first(where: {
                $0.target == .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 1)
            })
        )
        XCTAssertTrue(episode1.isCompleted)
        XCTAssertEqual(episode1.updatedAt, ISO8601DateFormatter.vesperPlain.date(from: "2024-01-03T12:00:00Z"))
        let movie = try XCTUnwrap(progress.first(where: { $0.target == .title(titleID: "tmdb:550") }))
        XCTAssertTrue(movie.isCompleted)
        XCTAssertEqual(movie.updatedAt, ISO8601DateFormatter.vesperPlain.date(from: "2024-01-05T20:00:00Z"))
        let episode2 = try XCTUnwrap(
            progress.first(where: {
                $0.target == .episode(titleID: "tmdb:1396", seasonNumber: 2, episodeNumber: 1)
            })
        )
        XCTAssertEqual(episode2.updatedAt, newer)

        let libraryIDs = Set(manager.library(for: main.id).map(\.title.id))
        XCTAssertEqual(libraryIDs, ["tmdb:1396", "tmdb:438631"])

        let historyRequest = try XCTUnwrap(
            MockURLProtocol.requests.first(where: { $0.method == "POST" && $0.path == "/sync/history" })
        )
        XCTAssertNotNil(historyRequest.jsonObject?["shows"])
        let listRequest = try XCTUnwrap(
            MockURLProtocol.requests.first(where: { $0.method == "POST" && $0.path == "/sync/add-to-list" })
        )
        let movies = try XCTUnwrap(listRequest.jsonObject?["movies"] as? [[String: Any]])
        XCTAssertEqual((movies.first?["ids"] as? [String: Any])?["tmdb"] as? String, "438631")
    }
}

private extension ISO8601DateFormatter {
    static let vesperFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let vesperPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
