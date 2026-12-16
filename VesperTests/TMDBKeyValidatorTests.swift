import XCTest
@testable import Vesper

final class TMDBKeyValidatorTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - Fixtures

    private static let resultsJSON = #"{"page":1,"results":[{"id":550,"title":"Fight Club"}],"total_pages":1,"total_results":1}"#
    private static let fightClubJSON = #"{"results":[{"id":550,"title":"Fight Club"}]}"#
    private static let invalidKeyJSON = #"{"success":false,"status_code":7,"status_message":"Invalid API key: You must be granted a valid key."}"#

    private func htmlBlock(status: Int = 200) -> MockURLProtocol.Stub {
        MockURLProtocol.Stub(
            statusCode: status,
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Data("<html><body>Blocked by ISP portal</body></html>".utf8)
        )
    }

    private func validate(
        key: String = "test-key",
        baseURL: URL = TMDBClient.defaultBaseURL,
        hedgeDelay: TimeInterval = 0.05,
        overallTimeout: TimeInterval = 0.6
    ) async -> TMDBKeyValidation {
        await TMDBKeyValidator.validate(
            key: key,
            baseURL: baseURL,
            session: MockURLProtocol.makeSession(timeout: 30),
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout
        )
    }

    private func assertUnreachable(
        _ validation: TMDBKeyValidation,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case .unreachable = validation { return }
        XCTFail("Expected unreachable, got \(validation)", file: file, line: line)
    }

    private func assertInvalid(
        _ validation: TMDBKeyValidation,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if case .invalid = validation { return }
        XCTFail("Expected invalid, got \(validation)", file: file, line: line)
    }

    private func makeClient(
        responseCache: TMDBResponseCache,
        baseURL: URL = TMDBClient.defaultBaseURL,
        hedgeDelay: TimeInterval = 0.05,
        overallTimeout: TimeInterval = 0.6
    ) -> TMDBClient {
        TMDBClient(
            session: MockURLProtocol.makeSession(timeout: 30),
            baseURL: baseURL,
            apiKey: "test-key",
            maxAttempts: 1,
            retryDelay: 0.02,
            requestTimeout: 12,
            responseCache: responseCache,
            cacheEnabled: true,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout,
            retryAfterCap: 0.2,
            networkPathObserver: nil
        )
    }

    private func makeTemporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperTMDBValidatorTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    // MARK: - Key validation

    func testEmptyKeyIsEmptyWithoutNetworkRequest() async {
        MockURLProtocol.setHandler { _ in .json(Self.resultsJSON) }
        let result = await validate(key: "   \n ")
        XCTAssertEqual(result, .empty)
        XCTAssertEqual(MockURLProtocol.requestCount, 0)
    }

    func testValidKeyReturnsValid() async {
        MockURLProtocol.setHandler { _ in .json(Self.resultsJSON) }
        let result = await validate()
        XCTAssertEqual(result, .valid)
        XCTAssertEqual(MockURLProtocol.requests.first?.path, "/3/trending/movie/week")
        XCTAssertEqual(MockURLProtocol.requests.first?.queryValue("api_key"), "test-key")
    }

    func testGenuineTMDB401IsInvalidKey() async {
        MockURLProtocol.setHandler { _ in .json(Self.invalidKeyJSON, status: 401) }
        let result = await validate()
        XCTAssertEqual(result, .invalid("TMDB rejected this API key (HTTP 401)."))
    }

    func testNetworkErrorIsUnreachableNotInvalid() async {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Stub(error: URLError(.notConnectedToInternet))
        }
        let result = await validate()
        assertUnreachable(result)
        if case .unreachable(let message) = result {
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testHTMLBlockPageIsUnreachableNotInvalid() async {
        MockURLProtocol.setHandler { [self] _ in htmlBlock(status: 200) }
        let result = await validate()
        XCTAssertEqual(result, .unreachable("The server response was not valid TMDB JSON."))
        let hosts = Set(MockURLProtocol.requests.compactMap { $0.url.host })
        XCTAssertEqual(hosts, ["api.themoviedb.org", "api.tmdb.org"])
    }

    func testNonTMDBJSONBlockPageIsUnreachableNotInvalid() async {
        MockURLProtocol.setHandler { _ in
            .json(#"{"portal":"hotel","message":"login required","token":"abc"}"#)
        }
        let result = await validate()
        XCTAssertEqual(result, .unreachable("The server response was not valid TMDB JSON."))
    }

    func testServerErrorAndRateLimitAreUnreachableNotInvalid() async {
        MockURLProtocol.setHandler { _ in
            .json(#"{"status_code":11,"status_message":"Internal error"}"#, status: 503)
        }
        var result = await validate()
        XCTAssertEqual(
            result,
            .unreachable("TMDB is temporarily unavailable (HTTP 503). Try again later.")
        )
        // maxAttempts is 1, so a transient server error is not retried.
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        MockURLProtocol.setHandler { _ in
            .json(#"{"status_code":25,"status_message":"Rate limit exceeded"}"#, status: 429)
        }
        result = await validate()
        XCTAssertEqual(
            result,
            .unreachable("TMDB is temporarily unavailable (HTTP 429). Try again later.")
        )
    }

    func testBlockedPrimaryFailsOverToAlternateHost() async {
        MockURLProtocol.setHandler { [self] request in
            if request.url.host == "api.themoviedb.org" {
                return htmlBlock(status: 200)
            }
            return .json(Self.resultsJSON)
        }
        let result = await validate(hedgeDelay: 1.5)
        XCTAssertEqual(result, .valid)
        let hosts = MockURLProtocol.requests.compactMap { $0.url.host }
        XCTAssertEqual(hosts.first, "api.themoviedb.org")
        XCTAssertTrue(hosts.contains("api.tmdb.org"))
    }

    func testCustomBaseURLOnlyContactsConfiguredHost() async {
        let custom = URL(string: "https://tmdb.example.test/3")!

        MockURLProtocol.setHandler { _ in .json(Self.resultsJSON) }
        var result = await validate(baseURL: custom)
        XCTAssertEqual(result, .valid)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)
        XCTAssertTrue(MockURLProtocol.requests.allSatisfy { $0.url.host == "tmdb.example.test" })

        MockURLProtocol.setHandler { [self] _ in htmlBlock(status: 200) }
        result = await validate(baseURL: custom)
        assertUnreachable(result)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)
        XCTAssertEqual(MockURLProtocol.requests.first?.url.host, "tmdb.example.test")
    }

    func testClassifyMapsErrors() {
        XCTAssertEqual(TMDBKeyValidator.classify(.missingAPIKey), .empty)
        XCTAssertEqual(
            TMDBKeyValidator.classify(.httpStatus(401)),
            .invalid("TMDB rejected this API key (HTTP 401).")
        )
        XCTAssertEqual(
            TMDBKeyValidator.classify(.httpStatus(403)),
            .invalid("TMDB returned HTTP status 403.")
        )
        assertUnreachable(TMDBKeyValidator.classify(.httpStatus(429)))
        assertUnreachable(TMDBKeyValidator.classify(.httpStatus(500)))
        assertUnreachable(TMDBKeyValidator.classify(.httpStatus(502)))
        assertUnreachable(TMDBKeyValidator.classify(.httpStatus(503)))
        assertUnreachable(TMDBKeyValidator.classify(.httpStatus(504)))
        assertUnreachable(TMDBKeyValidator.classify(.unreachable("offline")))
        assertUnreachable(TMDBKeyValidator.classify(.invalidResponse))
        assertUnreachable(TMDBKeyValidator.classify(.decodingFailed("bad json")))
        assertUnreachable(TMDBKeyValidator.classify(.invalidURL))
    }

    // MARK: - TMDBClient response classification & stale cache

    func testNonTMDBJSONBlockPageFailsOver() async throws {
        MockURLProtocol.setHandler { request in
            if request.url.host == "api.themoviedb.org" {
                return .json(#"{"portal":"hotel","message":"login required"}"#)
            }
            return .json(Self.fightClubJSON)
        }
        let client = makeClient(responseCache: TMDBResponseCache(diskDirectory: nil))
        let movies = try await client.trending(kind: .movie)
        XCTAssertEqual(movies.map(\.name), ["Fight Club"])
        let hosts = Set(MockURLProtocol.requests.compactMap { $0.url.host })
        XCTAssertEqual(hosts, ["api.themoviedb.org", "api.tmdb.org"])
    }

    func testStaleCacheServedForServerErrorsButNot401() async throws {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var date = Date(timeIntervalSince1970: 1_700_000_000)
            var now: Date {
                lock.lock()
                defer { lock.unlock() }
                return date
            }
            func advance(_ interval: TimeInterval) {
                lock.lock()
                date = date.addingTimeInterval(interval)
                unlockLock()
            }
            private func unlockLock() { lock.unlock() }
        }

        // 5xx after the fresh window: serve stale until the 14 day window.
        let directory = makeTemporaryDirectory()
        let clock = Clock()
        MockURLProtocol.setHandler { _ in .json(Self.fightClubJSON) }
        let writer = makeClient(
            responseCache: TMDBResponseCache(diskDirectory: directory, nowProvider: { clock.now })
        )
        _ = try await writer.trending(kind: .movie)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        clock.advance(7 * 60 * 60)
        MockURLProtocol.setHandler { _ in
            .json(#"{"status_code":11,"status_message":"Internal error"}"#, status: 503)
        }
        let staleClient = makeClient(
            responseCache: TMDBResponseCache(diskDirectory: directory, nowProvider: { clock.now })
        )
        let stale = try await staleClient.requestWithOrigin(
            path: "trending/movie/week",
            queryItems: [URLQueryItem(name: "page", value: "1")]
        )
        switch stale.origin {
        case .staleCache:
            break
        default:
            XCTFail("Expected stale cache for 5xx, got \(stale.origin)")
        }
        XCTAssertEqual(
            TMDBClient.titles(from: stale.json, defaultKind: .movie).map(\.name),
            ["Fight Club"]
        )

        // A genuine 401 is authoritative and must not be masked by stale data.
        let authDirectory = makeTemporaryDirectory()
        let authClock = Clock()
        MockURLProtocol.setHandler { _ in .json(Self.fightClubJSON) }
        let authWriter = makeClient(
            responseCache: TMDBResponseCache(
                diskDirectory: authDirectory,
                nowProvider: { authClock.now }
            )
        )
        _ = try await authWriter.trending(kind: .movie)
        authClock.advance(7 * 60 * 60)
        MockURLProtocol.setHandler { _ in .json(Self.invalidKeyJSON, status: 401) }
        let authClient = makeClient(
            responseCache: TMDBResponseCache(
                diskDirectory: authDirectory,
                nowProvider: { authClock.now }
            )
        )
        do {
            _ = try await authClient.trending(kind: .movie)
            XCTFail("Expected 401 to surface instead of stale cache")
        } catch let error as TMDBError {
            XCTAssertEqual(error, .httpStatus(401))
        }
    }
}
