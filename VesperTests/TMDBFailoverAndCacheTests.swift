import XCTest
@testable import Vesper

final class TMDBFailoverAndCacheTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    private final class MutableClock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date

        init(_ date: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.date = date
        }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return date
        }

        func advance(_ interval: TimeInterval) {
            lock.lock()
            date = date.addingTimeInterval(interval)
            lock.unlock()
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            value += 1
            return value
        }
    }

    private func makeClient(
        apiKey: String = "test-key",
        baseURL: URL = TMDBClient.defaultBaseURL,
        responseCache: TMDBResponseCache = TMDBResponseCache(diskDirectory: nil),
        cacheEnabled: Bool = true,
        maxAttempts: Int = 3,
        retryDelay: TimeInterval = 0.02,
        hedgeDelay: TimeInterval = 0.15,
        overallTimeout: TimeInterval = 0.9,
        retryAfterCap: TimeInterval = 0.2,
        observer: NetworkPathObserver? = nil
    ) -> TMDBClient {
        TMDBClient(
            session: MockURLProtocol.makeSession(timeout: 30),
            baseURL: baseURL,
            apiKey: apiKey,
            maxAttempts: maxAttempts,
            retryDelay: retryDelay,
            requestTimeout: 12,
            responseCache: responseCache,
            cacheEnabled: cacheEnabled,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout,
            retryAfterCap: retryAfterCap,
            networkPathObserver: observer
        )
    }

    private func htmlBlock() -> MockURLProtocol.Stub {
        MockURLProtocol.Stub(
            statusCode: 200,
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Data("<html><body>Blocked by ISP</body></html>".utf8),
            delay: 0.01
        )
    }

    private static let fightClubJSON = #"{"results":[{"id":550,"title":"Fight Club"}]}"#
    private static let breakingBadJSON = #"{"results":[{"id":1396,"name":"Breaking Bad"}]}"#

    // MARK: - Failover

    func testDefaultHostHangsAlternateWinsAndIsRemembered() async throws {
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            switch request.path {
            case "/3/trending/movie/week":
                if host == "api.themoviedb.org" {
                    return .json("{}", delay: 5.0)
                }
                return .json(Self.fightClubJSON, delay: 0.02)
            case "/3/trending/tv/week":
                if host == "api.themoviedb.org" {
                    return .json("{}", delay: 5.0)
                }
                return .json(Self.breakingBadJSON, delay: 0.02)
            default:
                return .json("{}", delay: 5.0)
            }
        }

        let client = makeClient(hedgeDelay: 0.15, overallTimeout: 1.0)
        let start = Date()
        let movies = try await client.trending(kind: .movie)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(movies.map(\.name), ["Fight Club"])
        XCTAssertGreaterThanOrEqual(elapsed, 0.13)
        XCTAssertLessThan(elapsed, 0.8)

        let firstPathRequests = MockURLProtocol.requests.filter { $0.path == "/3/trending/movie/week" }
        XCTAssertEqual(firstPathRequests.first?.url.host, "api.themoviedb.org")
        XCTAssertTrue(firstPathRequests.contains(where: { $0.url.host == "api.tmdb.org" }))

        // The winning alternate is remembered: the next request goes straight to it.
        let series = try await client.trending(kind: .series)
        XCTAssertEqual(series.map(\.name), ["Breaking Bad"])
        let secondPathRequests = MockURLProtocol.requests.filter { $0.path == "/3/trending/tv/week" }
        XCTAssertEqual(secondPathRequests.count, 1)
        XCTAssertEqual(secondPathRequests.first?.url.host, "api.tmdb.org")
    }

    func testRememberedHostFailureFailsOverToDefaultAndRemembersDefault() async throws {
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            switch request.path {
            case "/3/trending/movie/week":
                if host == "api.themoviedb.org" {
                    return .json("{}", delay: 5.0)
                }
                return .json(Self.fightClubJSON, delay: 0.02)
            case "/3/trending/tv/week":
                if host == "api.tmdb.org" {
                    throw URLError(.cannotConnectToHost)
                }
                return .json(Self.breakingBadJSON, delay: 0.02)
            case "/3/movie/popular":
                if host == "api.themoviedb.org" {
                    return .json(#"{"results":[{"id":13,"title":"Forrest Gump"}]}"#)
                }
                return .json("{}", delay: 5.0)
            default:
                return .json("{}", delay: 5.0)
            }
        }

        let client = makeClient(hedgeDelay: 0.15, overallTimeout: 1.0)
        _ = try await client.trending(kind: .movie)

        let start = Date()
        let series = try await client.trending(kind: .series)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(series.map(\.name), ["Breaking Bad"])
        // Remembered alternate fails immediately, so the default host is tried right away.
        XCTAssertLessThan(elapsed, 0.4)
        let tvRequests = MockURLProtocol.requests.filter { $0.path == "/3/trending/tv/week" }
        XCTAssertEqual(tvRequests.map { $0.url.host }, ["api.tmdb.org", "api.themoviedb.org"])

        // Default won last, so it is remembered for the next call.
        let popular = try await client.popular(kind: .movie)
        XCTAssertEqual(popular.map(\.name), ["Forrest Gump"])
        let popularRequests = MockURLProtocol.requests.filter { $0.path == "/3/movie/popular" }
        XCTAssertEqual(popularRequests.count, 1)
        XCTAssertEqual(popularRequests.first?.url.host, "api.themoviedb.org")
    }

    func testHTMLBlockPageFailsOverEvenWithSuccessStatus() async throws {
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            if request.path == "/3/trending/movie/week" {
                if host == "api.themoviedb.org" {
                    return self.htmlBlock()
                }
                return .json(Self.fightClubJSON)
            }
            if request.path == "/3/movie/popular" {
                if host == "api.themoviedb.org" {
                    return MockURLProtocol.Stub(
                        statusCode: 403,
                        headers: ["Content-Type": "text/html"],
                        body: Data("<html>Forbidden portal</html>".utf8),
                        delay: 0.01
                    )
                }
                return .json(#"{"results":[{"id":13,"title":"Forrest Gump"}]}"#)
            }
            return .json("{}", delay: 5.0)
        }

        let client = makeClient()
        let movies = try await client.trending(kind: .movie)
        XCTAssertEqual(movies.map(\.name), ["Fight Club"])
        let firstRequests = MockURLProtocol.requests.filter { $0.path == "/3/trending/movie/week" }
        XCTAssertTrue(firstRequests.contains(where: { $0.url.host == "api.tmdb.org" }))

        let popular = try await client.popular(kind: .movie)
        XCTAssertEqual(popular.map(\.name), ["Forrest Gump"])
        let popularRequests = MockURLProtocol.requests.filter { $0.path == "/3/movie/popular" }
        XCTAssertEqual(popularRequests.count, 1)
        XCTAssertEqual(popularRequests.first?.url.host, "api.tmdb.org")
    }

    func testTLSErrorsFailOver() async throws {
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            if host == "api.themoviedb.org" {
                switch request.path {
                case "/3/trending/movie/week":
                    return MockURLProtocol.Stub(error: URLError(.secureConnectionFailed))
                case "/3/movie/popular":
                    return MockURLProtocol.Stub(error: URLError(.serverCertificateUntrusted))
                default:
                    return MockURLProtocol.Stub(error: URLError(.serverCertificateHasUnknownRoot))
                }
            }
            if request.path == "/3/trending/movie/week" {
                return .json(Self.fightClubJSON)
            }
            return .json(#"{"results":[{"id":13,"title":"Forrest Gump"}]}"#)
        }

        let client = makeClient()
        let movies = try await client.trending(kind: .movie)
        XCTAssertEqual(movies.map(\.name), ["Fight Club"])
        let popular = try await client.popular(kind: .movie)
        XCTAssertEqual(popular.map(\.name), ["Forrest Gump"])
        XCTAssertFalse(MockURLProtocol.requests.isEmpty)
    }

    func testJSON401IsAuthoritativeAndDoesNotFailOver() async throws {
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            switch request.path {
            case "/3/trending/movie/week":
                if host == "api.themoviedb.org" {
                    return .json(
                        #"{"success":false,"status_code":7,"status_message":"Invalid API key"}"#,
                        status: 401
                    )
                }
                return .json(Self.fightClubJSON)
            case "/3/movie/popular":
                if host == "api.themoviedb.org" {
                    return .json(#"{"results":[{"id":13,"title":"Forrest Gump"}]}"#)
                }
                return .json("{}", delay: 5.0)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = makeClient()
        do {
            _ = try await client.trending(kind: .movie)
            XCTFail("Expected authoritative HTTP 401")
        } catch let error as TMDBError {
            XCTAssertEqual(error, .httpStatus(401))
        }
        let trendingRequests = MockURLProtocol.requests.filter { $0.path == "/3/trending/movie/week" }
        XCTAssertEqual(trendingRequests.count, 1)
        XCTAssertEqual(trendingRequests.first?.url.host, "api.themoviedb.org")

        // A JSON answer proves the host works, so it is remembered.
        let popular = try await client.popular(kind: .movie)
        XCTAssertEqual(popular.map(\.name), ["Forrest Gump"])
        let popularRequests = MockURLProtocol.requests.filter { $0.path == "/3/movie/popular" }
        XCTAssertEqual(popularRequests.count, 1)
        XCTAssertEqual(popularRequests.first?.url.host, "api.themoviedb.org")
    }

    func testCustomBaseURLNeverContactsTMDBHosts() async throws {
        let mirror = URL(string: "https://mirror.example.com/3")!
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.host, "mirror.example.com")
            return .json(Self.fightClubJSON)
        }

        let client = makeClient(baseURL: mirror, hedgeDelay: 0.05, overallTimeout: 0.5)
        let movies = try await client.trending(kind: .movie)
        XCTAssertEqual(movies.map(\.name), ["Fight Club"])
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        XCTAssertTrue(MockURLProtocol.requests.allSatisfy {
            $0.url.host == "mirror.example.com"
        })

        // A hanging custom base URL fails within the overall budget and never
        // falls back to either TMDB host.
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.host, "mirror.example.com")
            return .json("{}", delay: 5.0)
        }
        let slow = makeClient(baseURL: mirror, hedgeDelay: 0.05, overallTimeout: 0.3)
        let start = Date()
        do {
            _ = try await slow.popular(kind: .movie)
            XCTFail("Expected timeout")
        } catch {
            // expected
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.9)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
        XCTAssertEqual(MockURLProtocol.requests.first?.url.host, "mirror.example.com")
    }

    func testBothHostsDeadFailsWithinOverallBudget() async throws {
        MockURLProtocol.setHandler { _ in
            .json("{}", delay: 5.0)
        }

        let client = makeClient(maxAttempts: 3, hedgeDelay: 0.15, overallTimeout: 0.5)
        let start = Date()
        do {
            _ = try await client.trending(kind: .movie)
            XCTFail("Expected failure when both hosts hang")
        } catch {
            // expected
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(elapsed, 0.42)
        XCTAssertLessThan(elapsed, 1.2)
        let hosts = Set(MockURLProtocol.requests.compactMap { $0.url.host })
        XCTAssertEqual(hosts, Set(["api.themoviedb.org", "api.tmdb.org"]))
    }

    func testBothHostsConnectionErrorsFailFastAfterTryingBoth() async throws {
        MockURLProtocol.setHandler { request in
            if request.url.host == "api.themoviedb.org" {
                throw URLError(.dnsLookupFailed)
            }
            throw URLError(.cannotConnectToHost)
        }

        let client = makeClient(hedgeDelay: 0.15, overallTimeout: 0.6)
        let start = Date()
        do {
            _ = try await client.trending(kind: .movie)
            XCTFail("Expected failure")
        } catch {
            // expected
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.4)
        XCTAssertEqual(MockURLProtocol.requests.count, 2)
    }

    func testRetryAfterIsRespectedAndCapped() async throws {
        let counter = Counter()
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.host, "api.themoviedb.org")
            let call = counter.next()
            if call == 1 {
                return MockURLProtocol.Stub(
                    statusCode: 429,
                    headers: [
                        "Content-Type": "application/json",
                        "Retry-After": "10"
                    ],
                    body: Data(#"{"status_code":25,"status_message":"rate limited"}"#.utf8),
                    delay: 0
                )
            }
            return .json(Self.fightClubJSON)
        }

        let client = makeClient(
            maxAttempts: 3,
            retryDelay: 0.01,
            hedgeDelay: 0.15,
            overallTimeout: 1.0,
            retryAfterCap: 0.2
        )
        let start = Date()
        let movies = try await client.trending(kind: .movie)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(movies.map(\.name), ["Fight Club"])
        XCTAssertEqual(counter.next(), 3) // two requests were made
        XCTAssertGreaterThanOrEqual(elapsed, 0.17)
        XCTAssertLessThan(elapsed, 0.7)
    }

    func testPathChangeForgetsRememberedHost() async throws {
        let observer = NetworkPathObserver(watchesSystemPath: false)
        MockURLProtocol.setHandler { request in
            let host = request.url.host ?? ""
            switch request.path {
            case "/3/trending/movie/week":
                if host == "api.themoviedb.org" {
                    return .json("{}", delay: 5.0)
                }
                return .json(Self.fightClubJSON, delay: 0.02)
            case "/3/movie/popular":
                if host == "api.themoviedb.org" {
                    return .json(#"{"results":[{"id":13,"title":"Default Host"}]}"#, delay: 0.01)
                }
                return .json(#"{"results":[{"id":14,"title":"Alternate Host"}]}"#, delay: 0.01)
            default:
                return .json("{}", delay: 5.0)
            }
        }

        let client = makeClient(
            cacheEnabled: false,
            hedgeDelay: 0.12,
            overallTimeout: 0.9,
            observer: observer
        )
        _ = try await client.trending(kind: .movie)

        // Remembered alternate is used.
        let beforeChange = try await client.popular(kind: .movie)
        XCTAssertEqual(beforeChange.map(\.name), ["Alternate Host"])

        observer.simulatePathChange(isSatisfied: true)

        // After a path change the default host is preferred again.
        let afterChange = try await client.popular(kind: .movie)
        XCTAssertEqual(afterChange.map(\.name), ["Default Host"])
        let popularRequests = MockURLProtocol.requests.filter { $0.path == "/3/movie/popular" }
        XCTAssertEqual(popularRequests.map { $0.url.host }, ["api.tmdb.org", "api.themoviedb.org"])
    }

    func testConcurrentFirstRequestsShareSingleHedgeWindow() async throws {
        MockURLProtocol.setHandler { request in
            if request.url.host == "api.themoviedb.org" {
                return .json("{}", delay: 5.0)
            }
            switch request.path {
            case "/3/trending/movie/week":
                return .json(Self.fightClubJSON, delay: 0.02)
            case "/3/trending/tv/week":
                return .json(Self.breakingBadJSON, delay: 0.02)
            case "/3/movie/popular":
                return .json(#"{"results":[{"id":13,"title":"Forrest Gump"}]}"#, delay: 0.02)
            default:
                return .json(#"{"results":[{"id":14,"title":"Top"}]}"#, delay: 0.02)
            }
        }

        let client = makeClient(hedgeDelay: 0.15, overallTimeout: 1.0)
        let start = Date()
        async let a = client.trending(kind: .movie)
        async let b = client.trending(kind: .series)
        async let c = client.popular(kind: .movie)
        async let d = client.topRated(kind: .movie)
        let results = try await (a, b, c, d)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(results.0.map(\.name), ["Fight Club"])
        XCTAssertEqual(results.1.map(\.name), ["Breaking Bad"])
        XCTAssertEqual(results.2.map(\.name), ["Forrest Gump"])
        XCTAssertEqual(results.3.map(\.name), ["Top"])
        // All four hedge in parallel in one window rather than multiplying it.
        XCTAssertLessThan(elapsed, 0.75)

        _ = try await client.popular(kind: .series)
        let seriesPopular = MockURLProtocol.requests.filter { $0.path == "/3/tv/popular" }
        XCTAssertEqual(seriesPopular.count, 1)
        XCTAssertEqual(seriesPopular.first?.url.host, "api.tmdb.org")
    }

    // MARK: - Cache key & persistent disk cache

    func testCacheKeyExcludesHostAndRawCredential() {
        let keyA = TMDBClient.cacheKey(
            path: "trending/movie/week",
            language: "en-US",
            queryItems: [URLQueryItem(name: "page", value: "1")],
            apiKey: "super-secret-api-key",
            isV4: false
        )
        let keyB = TMDBClient.cacheKey(
            path: "trending/movie/week",
            language: "en-US",
            queryItems: [URLQueryItem(name: "page", value: "1")],
            apiKey: "super-secret-api-key",
            isV4: false
        )
        let otherKey = TMDBClient.cacheKey(
            path: "trending/movie/week",
            language: "en-US",
            queryItems: [URLQueryItem(name: "page", value: "1")],
            apiKey: "another-key",
            isV4: false
        )
        XCTAssertEqual(keyA, keyB)
        XCTAssertNotEqual(keyA, otherKey)
        XCTAssertFalse(keyA.contains("super-secret-api-key"))
        XCTAssertFalse(keyA.lowercased().contains("themoviedb"))
        XCTAssertFalse(keyA.lowercased().contains("api.tmdb.org"))

        let v4Token = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.signature-part"
        let bearerKey = TMDBClient.cacheKey(
            path: "movie/550",
            language: "en-US",
            queryItems: [],
            apiKey: v4Token,
            isV4: true
        )
        XCTAssertFalse(bearerKey.contains(v4Token))
        XCTAssertFalse(bearerKey.contains("eyJhbGciOiJIUzI1NiJ9"))
    }

    func testFreshDiskCacheServedWithoutNetworkAcrossRelaunch() async throws {
        let directory = makeTemporaryDirectory()
        let clock = MutableClock()
        let cacheKey = "cache-key"

        MockURLProtocol.setHandler { _ in .json(Self.fightClubJSON) }
        let writerCache = TMDBResponseCache(
            diskDirectory: directory,
            nowProvider: { clock.now }
        )
        let writer = makeClient(apiKey: cacheKey, responseCache: writerCache)
        let first = try await writer.trending(kind: .movie)
        XCTAssertEqual(first.map(\.name), ["Fight Club"])
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        // New cache instance + new client behave like a relaunch.
        MockURLProtocol.setHandler { _ in
            throw URLError(.cannotConnectToHost)
        }
        let readerCache = TMDBResponseCache(
            diskDirectory: directory,
            nowProvider: { clock.now }
        )
        let reader = makeClient(apiKey: cacheKey, responseCache: readerCache)
        let second = try await reader.trending(kind: .movie)
        XCTAssertEqual(second.map(\.name), ["Fight Club"])
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
    }

    func testStaleDiskCacheServedWhenOfflineAndExpiresAfterStaleWindow() async throws {
        let directory = makeTemporaryDirectory()
        let clock = MutableClock()
        let cacheKey = "stale-key"

        MockURLProtocol.setHandler { _ in .json(Self.fightClubJSON) }
        let writerCache = TMDBResponseCache(diskDirectory: directory, nowProvider: { clock.now })
        let writer = makeClient(apiKey: cacheKey, responseCache: writerCache)
        _ = try await writer.trending(kind: .movie)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        // Past the 6 h list TTL, still inside the 14 day stale window.
        clock.advance(7 * 60 * 60)
        MockURLProtocol.setHandler { _ in
            throw URLError(.timedOut)
        }
        let staleCache = TMDBResponseCache(diskDirectory: directory, nowProvider: { clock.now })
        let offlineClient = makeClient(
            apiKey: cacheKey,
            responseCache: staleCache,
            hedgeDelay: 0.02,
            overallTimeout: 0.4
        )
        let staleResponse = try await offlineClient.requestWithOrigin(
            path: "trending/movie/week",
            queryItems: [URLQueryItem(name: "page", value: "1")]
        )
        let staleTitles = TMDBClient.titles(from: staleResponse.json, defaultKind: .movie)
        XCTAssertEqual(staleTitles.map(\.name), ["Fight Club"])
        switch staleResponse.origin {
        case .staleCache:
            break
        default:
            XCTFail("Expected stale cache response, got \(staleResponse.origin)")
        }
        XCTAssertGreaterThanOrEqual(MockURLProtocol.requestCount, 2)

        // Past the stale window the entry is ignored and the error surfaces.
        clock.advance(15 * 24 * 60 * 60)
        let expiredCache = TMDBResponseCache(diskDirectory: directory, nowProvider: { clock.now })
        let expiredClient = makeClient(
            apiKey: cacheKey,
            responseCache: expiredCache,
            hedgeDelay: 0.02,
            overallTimeout: 0.4
        )
        do {
            _ = try await expiredClient.trending(kind: .movie)
            XCTFail("Expected expired cache to fall through to network failure")
        } catch {
            // expected
        }
    }

    func testDiskCacheFilesContainNoCredentialAndAreSizeBounded() async throws {
        let directory = makeTemporaryDirectory()
        // Each envelope is ~130 bytes on disk (base64 payload plus timestamp),
        // so a 350 byte budget holds at most two or three entries.
        let cache = TMDBResponseCache(
            maxDiskBytes: 350,
            diskDirectory: directory
        )
        let apiKey = "super-secret-api-key-123"
        for index in 0..<6 {
            let json = "{\"results\":[{\"id\":\(index),\"title\":\"Movie \(index) padding padding padding\"}]}"
            await cache.store(Data(json.utf8), for: "list-\(index)-\(apiKey)")
        }

        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )
        XCTAssertFalse(files.isEmpty)
        XCTAssertLessThanOrEqual(files.count, 3)

        var totalSize = 0
        let hexPattern = try NSRegularExpression(pattern: "^[0-9a-f]{64}\\.cache\\.json$")
        for file in files {
            let name = file.lastPathComponent
            let nameRange = NSRange(name.startIndex..<name.endIndex, in: name)
            XCTAssertNotNil(hexPattern.firstMatch(in: name, range: nameRange), "Unexpected file name \(name)")
            XCTAssertFalse(name.contains(apiKey))
            let data = try Data(contentsOf: file)
            totalSize += data.count
            let content = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(content.contains(apiKey))
            XCTAssertFalse(content.contains("super-secret"))
        }
        XCTAssertLessThanOrEqual(totalSize, 350)
    }

    func testV4BearerTokenIsNotWrittenToCacheFiles() async throws {
        let directory = makeTemporaryDirectory()
        let token = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.very-secret-signature"
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.header("Authorization"), "Bearer \(token)")
            XCTAssertNil(request.queryValue("api_key"))
            return .json(Self.fightClubJSON)
        }

        let cache = TMDBResponseCache(diskDirectory: directory)
        let client = makeClient(apiKey: token, responseCache: cache)
        _ = try await client.trending(kind: .movie)

        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(files.isEmpty)
        for file in files {
            XCTAssertFalse(file.lastPathComponent.contains(token))
            let content = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            XCTAssertFalse(content.contains(token))
            XCTAssertFalse(content.contains("very-secret-signature"))
        }
    }

    func testCorruptDiskCacheFileIsIgnoredAndRemoved() async throws {
        let directory = makeTemporaryDirectory()
        let cache = TMDBResponseCache(diskDirectory: directory)
        await cache.store(Data(Self.fightClubJSON.utf8), for: "corrupt-key")

        let fileURL = directory.appendingPathComponent(
            TMDBResponseCache.sha256Hex("corrupt-key") + ".cache.json"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        try Data("not valid cache json".utf8).write(to: fileURL)

        let freshCache = TMDBResponseCache(diskDirectory: directory)
        let data = await freshCache.freshData(for: "corrupt-key")
        XCTAssertNil(data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    private func makeTemporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperTMDBTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }
}
