import XCTest
@testable import Vesper

@MainActor
final class SourceImporterAndReliabilityTests: XCTestCase {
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

    private func makeContainer(session: URLSession, label: String) async throws -> AppContainer {
        let storeRoot = try makeDirectory("store-\(label)")
        let downloadsDirectory = try makeDirectory("downloads-\(label)")
        let cacheDirectory = try makeDirectory("cache-\(label)")
        let pluginCacheDirectory = try makeDirectory("plugins-\(label)")
        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: true,
                activeVPNInterfaces: ["utun4"]
            )
        })

        let container = AppContainer(
            localStore: LocalStore(baseDirectory: storeRoot),
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: keepAlive,
            p2pGuard: guardInstance,
            stremioClient: StremioAddonClient(session: session),
            pluginRepositoryManager: PluginRepositoryManager(
                session: session,
                cacheDirectory: pluginCacheDirectory
            ),
            downloadsDirectory: downloadsDirectory,
            cacheDirectory: cacheDirectory
        )
        await container.bootstrap()
        return container
    }

    // MARK: - AddonURLNormalizer

    func testAddonURLNormalizerRewritesStremioAndEncodesTorrentioPipes() {
        let stremio = AddonURLNormalizer.manifestURL(
            from: "stremio://torrentio.strem.fun/manifest.json"
        )
        XCTAssertEqual(stremio?.absoluteString, "https://torrentio.strem.fun/manifest.json")

        let rawTorrentio = "https://torrentio.strem.fun/providers=yts,eztv|qualityfilter=480p/manifest.json"
        let torrentio = AddonURLNormalizer.manifestURL(from: rawTorrentio)
        XCTAssertNotNil(torrentio)
        XCTAssertEqual(torrentio?.host, "torrentio.strem.fun")
        XCTAssertTrue(torrentio?.absoluteString.contains("%7C") == true)
        XCTAssertTrue(torrentio?.absoluteString.contains("manifest.json") == true)
        XCTAssertEqual(torrentio?.absoluteString.components(separatedBy: "manifest.json").count, 2)

        let spaced = AddonURLNormalizer.normalize(
            "https://addon.example.com/path with spaces/[1080p]/manifest.json"
        )
        XCTAssertNotNil(spaced)
        XCTAssertTrue(spaced?.absoluteString.contains("path%20with%20spaces") == true)
        XCTAssertTrue(spaced?.absoluteString.contains("%5B1080p%5D") == true)

        let base = AddonURLNormalizer.manifestURL(from: "https://addon.example.com")
        XCTAssertEqual(base?.absoluteString, "https://addon.example.com/manifest.json")

        let trailingSlash = AddonURLNormalizer.manifestURL(from: "https://addon.example.com/sub/")
        XCTAssertEqual(trailingSlash?.absoluteString, "https://addon.example.com/sub/manifest.json")

        let existing = AddonURLNormalizer.manifestURL(
            from: "https://addon.example.com/sub/manifest.json?token=abc"
        )
        XCTAssertEqual(
            existing?.absoluteString,
            "https://addon.example.com/sub/manifest.json?token=abc"
        )

        XCTAssertNil(AddonURLNormalizer.normalize("not a url"))
    }

    // MARK: - StreamAggregator lazy IMDb resolution

    func testStreamAggregatorResolvesMissingIMDbIDViaTMDBBeforeAddonQuery() async throws {
        let store = try makeDirectory("store-aggregator")
        let profileManager = try await TorrentTestSupport.makeProfileManager(baseDirectory: store)
        let addon = Addon(
            id: "com.torrentio",
            name: "Torrentio",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
            resources: ["stream"],
            types: ["movie"],
            isEnabled: true
        )
        try await profileManager.upsertAddon(addon)

        MockURLProtocol.setHandler { request in
            switch request.path {
            case "/3/movie/550":
                return .json("""
                {
                  "id": 550,
                  "title": "Fight Club",
                  "external_ids": {"imdb_id": "tt0137523"}
                }
                """)
            case "/stream/movie/tt0137523.json":
                return .json("""
                {"streams":[{"url":"https://cdn.example.com/fight-club.mkv","name":"1080p","title":"Fight Club"}]}
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let tmdb = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "test-key",
            maxAttempts: 1,
            responseCache: TMDBResponseCache(diskDirectory: nil),
            networkPathObserver: nil
        )
        let aggregator = StreamAggregator(
            profileManager: profileManager,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            perSourceTimeout: 3,
            tmdbClient: tmdb
        )
        let title = Title(
            tmdbID: 550,
            externalIDs: ExternalIDs(imdbID: nil),
            name: "Fight Club",
            kind: .movie
        )

        var batches: [StreamBatch] = []
        for await batch in aggregator.streams(for: title) {
            batches.append(batch)
        }

        let addonBatch = try XCTUnwrap(batches.first(where: { $0.source == .addon(id: "com.torrentio") }))
        XCTAssertEqual(addonBatch.streams.count, 1)
        XCTAssertEqual(
            addonBatch.streams.first?.source,
            .direct(url: URL(string: "https://cdn.example.com/fight-club.mkv")!)
        )
        let requestPaths = MockURLProtocol.requests.map(\.path)
        XCTAssertTrue(requestPaths.contains("/3/movie/550"))
        XCTAssertTrue(requestPaths.contains("/stream/movie/tt0137523.json"))
        XCTAssertFalse(requestPaths.contains("/stream/movie/tmdb:550.json"))
        XCTAssertTrue(MockURLProtocol.requests.contains(where: {
            $0.path == "/3/movie/550"
                && $0.queryValue("append_to_response") == "external_ids,credits,videos,images"
        }))
    }

    // MARK: - TMDB reliability

    func testTMDBClientV4BearerTokenDetectionOmitsAPIKeyQuery() async throws {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ2ZXNwZXIifQ.signature"
        let longOpaqueToken = String(repeating: "a", count: 50)

        MockURLProtocol.setHandler { request in
            switch request.path {
            case "/3/trending/movie/week":
                return .json("""
                {"results":[{"id":550,"title":"Fight Club"}]}
                """)
            case "/3/movie/popular":
                return .json("""
                {"results":[{"id":13,"title":"Forrest Gump"}]}
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let jwtClient = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: jwt,
            responseCache: TMDBResponseCache(diskDirectory: nil)
        )
        _ = try await jwtClient.trending(kind: .movie)

        let firstRequest = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(firstRequest.header("Authorization"), "Bearer \(jwt)")
        XCTAssertNil(firstRequest.queryValue("api_key"))
        XCTAssertEqual(firstRequest.queryValue("language"), "en-US")

        let opaqueClient = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: longOpaqueToken,
            responseCache: TMDBResponseCache(diskDirectory: nil)
        )
        _ = try await opaqueClient.popular(kind: .movie)

        let secondRequest = try XCTUnwrap(MockURLProtocol.requests.last)
        XCTAssertEqual(secondRequest.header("Authorization"), "Bearer \(longOpaqueToken)")
        XCTAssertNil(secondRequest.queryValue("api_key"))
    }

    func testTMDBClientRetriesTransientNetworkAndHTTPFailures() async throws {
        let lock = NSLock()
        var attemptsByPath: [String: Int] = [:]

        MockURLProtocol.setHandler { request in
            lock.lock()
            let attempt = (attemptsByPath[request.path] ?? 0) + 1
            attemptsByPath[request.path] = attempt
            lock.unlock()

            switch request.path {
            case "/3/trending/movie/week":
                if attempt == 1 {
                    return MockURLProtocol.Stub(error: URLError(.timedOut))
                }
                return .json("""
                {"results":[{"id":550,"title":"Fight Club"}]}
                """)
            case "/3/movie/popular":
                if attempt == 1 {
                    return .json(
                        #"{"status_code":11,"status_message":"Internal error"}"#,
                        status: 503
                    )
                }
                return .json("""
                {"results":[{"id":13,"title":"Forrest Gump"}]}
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "test-key",
            maxAttempts: 3,
            retryDelay: 0.001,
            responseCache: TMDBResponseCache(diskDirectory: nil)
        )

        let trending = try await client.trending(kind: .movie)
        XCTAssertEqual(trending.map(\.name), ["Fight Club"])

        let popular = try await client.popular(kind: .movie)
        XCTAssertEqual(popular.map(\.name), ["Forrest Gump"])

        XCTAssertEqual(MockURLProtocol.requestCount, 4)
    }

    func testTMDBClientResponseCacheAvoidsDuplicateNetworkCallAndCanBeBypassed() async throws {
        let lock = NSLock()
        var count = 0
        let handler: MockURLProtocol.Handler = { _ in
            lock.lock()
            count += 1
            lock.unlock()
            return .json("""
            {"results":[{"id":550,"title":"Fight Club"}]}
            """)
        }

        MockURLProtocol.setHandler(handler)
        let cachedClient = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "test-key",
            responseCache: TMDBResponseCache(diskDirectory: nil)
        )
        let first = try await cachedClient.trending(kind: .movie)
        let second = try await cachedClient.trending(kind: .movie)
        XCTAssertEqual(first.map(\.name), ["Fight Club"])
        XCTAssertEqual(second.map(\.name), ["Fight Club"])
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        MockURLProtocol.setHandler(handler)
        let uncachedClient = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "test-key",
            responseCache: TMDBResponseCache(diskDirectory: nil),
            cacheEnabled: false
        )
        _ = try await uncachedClient.trending(kind: .movie)
        _ = try await uncachedClient.trending(kind: .movie)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)
    }

    func testTMDBImageURLPassthroughsFullURLs() {
        XCTAssertEqual(
            TMDBImageURL.poster("https://cdn.example.com/poster.jpg")?.absoluteString,
            "https://cdn.example.com/poster.jpg"
        )
        XCTAssertEqual(
            TMDBImageURL.backdrop("http://cdn.example.com/backdrop.jpg")?.absoluteString,
            "http://cdn.example.com/backdrop.jpg"
        )
        XCTAssertEqual(
            TMDBImageURL.logo(" https://cdn.example.com/logo.png ")?.absoluteString,
            "https://cdn.example.com/logo.png"
        )
        XCTAssertNotNil(TMDBImageURL.poster("/poster.jpg"))
        XCTAssertEqual(
            TMDBImageURL.logo("/film.svg")?.absoluteString,
            "https://image.tmdb.org/t/p/w500/film.png",
            "iPadOS cannot draw SVG files"
        )
        XCTAssertEqual(
            TMDBImageURL.logo("/film.png")?.absoluteString,
            "https://image.tmdb.org/t/p/w500/film.png"
        )
    }

    // MARK: - Cinemeta fallback

    func testCinemetaFallbackMapsCatalogSearchAndMetaEpisodes() async throws {
        MockURLProtocol.setHandler { request in
            switch request.path {
            case "/catalog/movie/top.json":
                return .json("""
                {"metas":[{
                  "id":"tt0137523",
                  "type":"movie",
                  "name":"Fight Club",
                  "poster":"https://img.example.com/fc.jpg",
                  "background":"https://img.example.com/fc-bg.jpg",
                  "description":"Club.",
                  "releaseInfo":"1999",
                  "imdbRating":"8.4",
                  "genres":["Drama"]
                }]}
                """)
            case "/catalog/series/top.json":
                return .json("""
                {"metas":[{
                  "id":"tt0903747",
                  "type":"series",
                  "name":"Breaking Bad",
                  "poster":"https://img.example.com/bb.jpg",
                  "releaseInfo":"2008–2013",
                  "imdbRating":"9.5"
                }]}
                """)
            case "/catalog/movie/top/search=matrix.json":
                return .json("""
                {"metas":[{
                  "id":"tt0133093",
                  "type":"movie",
                  "name":"The Matrix",
                  "poster":"https://img.example.com/matrix.jpg",
                  "releaseInfo":"1999"
                }]}
                """)
            case "/catalog/series/top/search=matrix.json":
                return .json("{\"metas\":[]}")
            case "/meta/series/tt0903747.json":
                return .json("""
                {"meta":{
                  "id":"tt0903747",
                  "type":"series",
                  "name":"Breaking Bad",
                  "poster":"https://img.example.com/bb.jpg",
                  "background":"https://img.example.com/bb-bg.jpg",
                  "logo":"https://img.example.com/bb-logo.png",
                  "description":"Chemistry.",
                  "releaseInfo":"2008–2013",
                  "imdbRating":"9.5",
                  "genres":["Drama"],
                  "runtime":"47 min",
                  "cast":["Bryan Cranston","Aaron Paul"],
                  "videos":[
                    {"id":"tt0903747:1:2","season":1,"episode":2,"title":"Cat's in the Bag...","overview":"Second","thumbnail":"https://img.example.com/e2.jpg","released":"2008-01-27"},
                    {"id":"tt0903747:1:1","season":1,"episode":1,"title":"Pilot","overview":"First","thumbnail":"https://img.example.com/e1.jpg","released":"2008-01-20"}
                  ]
                }}
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = CinemetaFallbackClient(session: MockURLProtocol.makeSession())

        let shelves = try await client.homeShelves(limit: 20)
        XCTAssertEqual(shelves.movies.map(\.name), ["Fight Club"])
        XCTAssertEqual(shelves.series.map(\.name), ["Breaking Bad"])
        let movie = try XCTUnwrap(shelves.movies.first)
        XCTAssertEqual(movie.externalIDs.imdbID, "tt0137523")
        XCTAssertEqual(movie.tmdbID, CinemetaFallbackClient.fallbackTMDBID(for: "tt0137523"))
        XCTAssertLessThan(movie.tmdbID, 0)
        XCTAssertEqual(movie.posterPath, "https://img.example.com/fc.jpg")
        XCTAssertEqual(movie.kind, .movie)
        XCTAssertEqual(movie.rating ?? 0, 8.4, accuracy: 0.001)

        let searchResults = try await client.search(query: "matrix")
        XCTAssertEqual(searchResults.map(\.name), ["The Matrix"])
        XCTAssertEqual(searchResults.first?.externalIDs.imdbID, "tt0133093")
        XCTAssertLessThan(searchResults.first?.tmdbID ?? 0, 0)

        let loadedDetails = try await client.titleDetails(imdbID: "tt0903747", kind: .series)
        let details = try XCTUnwrap(loadedDetails)
        XCTAssertEqual(details.title.externalIDs.imdbID, "tt0903747")
        XCTAssertEqual(details.title.imdbID, "tt0903747")
        XCTAssertEqual(details.title.kind, .series)
        XCTAssertEqual(details.title.posterPath, "https://img.example.com/bb.jpg")
        XCTAssertEqual(details.title.logoPath, "https://img.example.com/bb-logo.png")
        XCTAssertEqual(details.title.runtimeMinutes, 47)
        XCTAssertEqual(details.cast.map(\.name), ["Bryan Cranston", "Aaron Paul"])
        XCTAssertEqual(details.seasons.first?.seasonNumber, 1)
        XCTAssertEqual(details.seasons.first?.episodeCount, 2)
        XCTAssertEqual(
            details.title.tmdbID,
            CinemetaFallbackClient.fallbackTMDBID(for: "tt0903747")
        )

        let episodes = try await client.seasonEpisodes(for: details.title, seasonNumber: 1)
        XCTAssertEqual(episodes.map(\.episodeNumber), [1, 2])
        XCTAssertEqual(episodes.map(\.name), ["Pilot", "Cat's in the Bag..."])
        XCTAssertEqual(episodes.first?.titleID, details.title.id)
        XCTAssertEqual(episodes.first?.id, "\(details.title.id):s1e1")
        XCTAssertEqual(episodes.first?.stillPath, "https://img.example.com/e1.jpg")

        XCTAssertTrue(MockURLProtocol.requests.allSatisfy {
            $0.header("User-Agent") == AddonURLNormalizer.browserUserAgent
        })
    }

    // MARK: - SourceImporter: Nuvio backup

    func testNuvioBackupExtractsAddonsRepositoriesAndOptionalTMDBKey() throws {
        let json = """
        {
          "settings": {"tmdbApiKey": "backup-tmdb-key"},
          "addons": [
            {"manifestUrl": "stremio://torrentio.strem.fun/providers=yts,eztv|qualityfilter=480p/manifest.json"},
            "https://addon.example.com/manifest.json"
          ],
          "stremioAddons": [
            {"transportUrl": "https://other.example.com/manifest.json"}
          ],
          "repositories": [
            {"repoUrl": "https://repos.example.com/providers.json"},
            "https://plugins.example.com/plugins.json"
          ],
          "pluginRepositories": [
            {"manifestUrl": "https://nuvio.example.com/manifest.json"}
          ]
        }
        """

        let extraction = try SourceImporter.extractNuvioBackup(jsonString: json)
        XCTAssertEqual(extraction.addonURLs.count, 3)
        XCTAssertEqual(extraction.pluginRepositoryURLs.count, 3)
        XCTAssertEqual(extraction.tmdbAPIKey, "backup-tmdb-key")

        XCTAssertTrue(extraction.addonURLs.contains("https://addon.example.com/manifest.json"))
        XCTAssertTrue(extraction.addonURLs.contains("https://other.example.com/manifest.json"))
        XCTAssertTrue(extraction.addonURLs.contains(where: {
            $0.hasPrefix("https://torrentio.strem.fun/providers=yts,eztv%7C")
                && $0.hasSuffix("/manifest.json")
        }))
        XCTAssertTrue(extraction.pluginRepositoryURLs.contains("https://repos.example.com/providers.json"))
        XCTAssertTrue(extraction.pluginRepositoryURLs.contains("https://plugins.example.com/plugins.json"))
        XCTAssertTrue(extraction.pluginRepositoryURLs.contains("https://nuvio.example.com/manifest.json"))

        XCTAssertThrowsError(try SourceImporter.extractNuvioBackup(data: Data("not json".utf8)))
    }

    func testNuvioBackupImportRespectsTMDBKeyToggleAndReportsAlreadyPresent() async throws {
        MockURLProtocol.setHandler { request in
            switch (request.url.host, request.url.path) {
            case ("torrentio.example.com", "/manifest.json"):
                return .json("""
                {"id":"torrentio","name":"Torrentio","version":"1.0.0","resources":["stream"],"types":["movie"]}
                """)
            case ("repos.example.com", "/providers.json"):
                return .json("""
                {"name":"Community","providers":[
                  {"id":"plugin.a","name":"Alpha","version":"1.0.0","scriptUrl":"plugin-a.js"}
                ]}
                """)
            case ("repos.example.com", "/plugin-a.js"):
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/javascript"],
                    body: Data("module.exports = {};".utf8)
                )
            default:
                return .json("{}", status: 404)
            }
        }

        let session = MockURLProtocol.makeSession()
        let container = try await makeContainer(session: session, label: "backup")
        let importer = SourceImporter(session: session)

        let backup = Data("""
        {
          "addons": ["https://torrentio.example.com/manifest.json"],
          "repositories": ["https://repos.example.com/providers.json"],
          "tmdbApiKey": "tmdb-from-backup"
        }
        """.utf8)

        let first = try await importer.importNuvioBackup(
            data: backup,
            importTMDBKey: false,
            into: container
        )
        XCTAssertEqual(first.installedCount, 2)
        XCTAssertEqual(first.failedCount, 0)
        XCTAssertFalse(first.tmdbAPIKeyApplied)
        XCTAssertEqual(container.profileManager.settings.tmdbAPIKey, "")
        XCTAssertEqual(container.profileManager.addons.map(\.id), ["torrentio"])
        XCTAssertEqual(container.profileManager.pluginRepositories.count, 1)
        XCTAssertEqual(container.profileManager.plugins.map(\.id), ["plugin.a"])

        let second = try await importer.importNuvioBackup(
            data: backup,
            importTMDBKey: true,
            into: container
        )
        XCTAssertEqual(second.installedCount, 0)
        XCTAssertEqual(second.alreadyPresentCount, 2)
        XCTAssertTrue(second.tmdbAPIKeyApplied)
        XCTAssertEqual(container.profileManager.settings.tmdbAPIKey, "tmdb-from-backup")
    }

    // MARK: - SourceImporter: Stremio account

    func testStremioAccountImportLogsInFetchesCollectionAndInstallsAddons() async throws {
        let lock = NSLock()
        var loginBody: [String: Any]?
        var collectionBody: [String: Any]?

        MockURLProtocol.setHandler { request in
            switch request.url.path {
            case "/api/login":
                XCTAssertEqual(request.method, "POST")
                lock.lock()
                loginBody = request.jsonObject
                lock.unlock()
                return .json("""
                {"result":{"authKey":"temporary-auth-key","user":{"email":"viewer@example.com"}},"error":null}
                """)
            case "/api/addonCollectionGet":
                XCTAssertEqual(request.method, "POST")
                lock.lock()
                collectionBody = request.jsonObject
                lock.unlock()
                return .json("""
                {"result":{"addons":[
                  {"transportUrl":"https://addon.example.com/manifest.json"},
                  {"transportUrl":"stremio://other.example.com/manifest.json"}
                ]},"error":null}
                """)
            case "/manifest.json":
                switch request.url.host {
                case "addon.example.com":
                    return .json("""
                    {"id":"addon-one","name":"Addon One","version":"1.0.0","resources":["stream"],"types":["movie"]}
                    """)
                case "other.example.com":
                    return .json("""
                    {"id":"addon-two","name":"Addon Two","version":"1.0.0","resources":["stream"],"types":["series"]}
                    """)
                default:
                    return .json("{}", status: 404)
                }
            default:
                return .json("{}", status: 404)
            }
        }

        let session = MockURLProtocol.makeSession()
        let container = try await makeContainer(session: session, label: "stremio")
        let importer = SourceImporter(session: session)

        let result = try await importer.importStremioAccount(
            email: "viewer@example.com",
            password: "hunter2",
            into: container
        )
        XCTAssertEqual(result.installedCount, 2)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(Set(container.profileManager.addons.map(\.id)), ["addon-one", "addon-two"])

        let capturedLogin = try XCTUnwrap(loginBody)
        XCTAssertEqual(capturedLogin["email"] as? String, "viewer@example.com")
        XCTAssertEqual(capturedLogin["password"] as? String, "hunter2")

        let capturedCollection = try XCTUnwrap(collectionBody)
        XCTAssertEqual(capturedCollection["authKey"] as? String, "temporary-auth-key")
        XCTAssertEqual(capturedCollection["update"] as? Bool, true)

        let loginRequest = try XCTUnwrap(MockURLProtocol.requests.first(where: {
            $0.url.path == "/api/login"
        }))
        XCTAssertEqual(loginRequest.header("Content-Type"), "application/json")
    }

    func testStremioAccountErrorsDoNotLeakSecrets() async throws {
        MockURLProtocol.setHandler { _ in
            .json("""
            {"result":null,"error":{"code":1,"message":"Invalid credentials"}}
            """)
        }
        let importer = SourceImporter(session: MockURLProtocol.makeSession())
        do {
            _ = try await importer.fetchStremioAddonURLs(
                email: "viewer@example.com",
                password: "super-secret-password"
            )
            XCTFail("Expected Stremio login error")
        } catch {
            let description = error.localizedDescription
            XCTAssertFalse(description.contains("super-secret-password"))
            XCTAssertTrue(description.localizedCaseInsensitiveContains("invalid credentials"))
        }
    }

    // MARK: - SourceImporter: Bulk paste

    func testBulkPasteAutoDetectsMixedAddonAndPluginRepositoryURLs() async throws {
        MockURLProtocol.setHandler { request in
            switch (request.url.host, request.url.path) {
            case ("addon.example.com", "/manifest.json"):
                return .json("""
                {"id":"addon-one","name":"Addon One","version":"1.0.0","resources":["stream"],"types":["movie"]}
                """)
            case ("repos.example.com", "/providers.json"):
                return .json("""
                {"name":"Community","providers":[
                  {"id":"plugin.a","name":"Alpha","version":"1.0.0","scriptUrl":"plugin-a.js"}
                ]}
                """)
            case ("repos.example.com", "/plugin-a.js"):
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/javascript"],
                    body: Data("module.exports = {};".utf8)
                )
            case ("fail.example.com", "/manifest.json"):
                return .json("server error", status: 500)
            default:
                return .json("{}", status: 404)
            }
        }

        let parsed = SourceImporter.parseBulkURLs(
            "stremio://addon.example.com/manifest.json, https://repos.example.com/providers.json\n https://addon.example.com/manifest.json "
        )
        XCTAssertEqual(parsed.count, 2)
        XCTAssertTrue(parsed.contains("https://addon.example.com/manifest.json"))
        XCTAssertTrue(parsed.contains("https://repos.example.com/providers.json"))

        let session = MockURLProtocol.makeSession()
        let container = try await makeContainer(session: session, label: "bulk")
        let importer = SourceImporter(session: session)

        let text = """
        stremio://addon.example.com/manifest.json, https://repos.example.com/providers.json
        https://fail.example.com/manifest.json
        """
        let result = await importer.importBulkPaste(text, into: container)
        XCTAssertEqual(result.items.count, 3)
        XCTAssertEqual(result.installedCount, 2)
        XCTAssertEqual(result.alreadyPresentCount, 0)
        XCTAssertEqual(result.failedCount, 1)

        let addonItem = try XCTUnwrap(result.items.first(where: { $0.kind == .stremioAddon && $0.outcome == .installed }))
        XCTAssertEqual(addonItem.label, "Addon One")
        let repoItem = try XCTUnwrap(result.items.first(where: { $0.kind == .pluginRepository && $0.outcome == .installed }))
        XCTAssertEqual(repoItem.label, "Community")
        let failedItem = try XCTUnwrap(result.items.first(where: { $0.outcome == .failed }))
        XCTAssertTrue(failedItem.message?.contains("500") == true)
        XCTAssertEqual(container.profileManager.addons.map(\.id), ["addon-one"])
        XCTAssertEqual(container.profileManager.pluginRepositories.count, 1)
        XCTAssertEqual(container.profileManager.plugins.map(\.id), ["plugin.a"])

        let secondResult = await importer.importBulkPaste(
            "https://addon.example.com/manifest.json https://repos.example.com/providers.json",
            into: container
        )
        XCTAssertEqual(secondResult.installedCount, 0)
        XCTAssertEqual(secondResult.alreadyPresentCount, 2)
        XCTAssertEqual(secondResult.failedCount, 0)
    }
}
