import XCTest
@testable import Vesper

final class SkipSegmentResolverTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testIntroDBParsesTVMovieSegmentsAndReturnsEmptyOn404() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.host, "api.introdb.app")
            XCTAssertEqual(request.url.path, "/segments")
            switch request.queryValue("imdb_id") {
            case "tt0903747":
                XCTAssertEqual(request.queryValue("season"), "1")
                XCTAssertEqual(request.queryValue("episode"), "1")
                return .json("""
                {
                  "imdb_id": "tt0903747",
                  "media_type": "tv",
                  "season": 1,
                  "episode": 1,
                  "intro": {"start_sec": 2.5, "end_sec": 58, "start_ms": 2500, "end_ms": 58000, "confidence": 0.92},
                  "recap": {"start_sec": 0, "end_sec": 12.5},
                  "outro": null,
                  "post_credits": {"start_ms": 60000, "end_ms": 65000}
                }
                """)
            case "tt0371746":
                XCTAssertEqual(request.queryValue("is_movie"), "true")
                XCTAssertNil(request.queryValue("season"))
                XCTAssertNil(request.queryValue("episode"))
                return .json("""
                {
                  "imdb_id": "tt0371746",
                  "media_type": "movie",
                  "is_movie": true,
                  "intro": null,
                  "recap": null,
                  "outro": {"start_ms": 6500000, "end_ms": 7000000, "confidence": 0.8}
                }
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let client = IntroDBClient(session: MockURLProtocol.makeSession())
        let tvSegments = try await client.fetchSegments(
            imdbID: "tt0903747",
            season: 1,
            episode: 1,
            targetID: "tmdb:1396:s1e1"
        )
        XCTAssertEqual(tvSegments.count, 2)
        XCTAssertEqual(tvSegments[0].kind, .recap)
        XCTAssertEqual(tvSegments[0].startTime, 0, accuracy: 0.0001)
        XCTAssertEqual(tvSegments[0].endTime, 12.5, accuracy: 0.0001)
        XCTAssertEqual(tvSegments[0].source, "IntroDB")
        XCTAssertEqual(tvSegments[0].targetID, "tmdb:1396:s1e1")
        XCTAssertEqual(tvSegments[1].kind, .intro)
        XCTAssertEqual(tvSegments[1].startTime, 2.5, accuracy: 0.0001)
        XCTAssertEqual(tvSegments[1].endTime, 58, accuracy: 0.0001)
        XCTAssertEqual(tvSegments[1].confidence ?? 0, 0.92, accuracy: 0.0001)

        let movieSegments = try await client.fetchSegments(
            imdbID: "tt0371746",
            season: nil,
            episode: nil,
            targetID: "tmdb:1726"
        )
        XCTAssertEqual(movieSegments.count, 1)
        XCTAssertEqual(movieSegments[0].kind, .outro)
        XCTAssertEqual(movieSegments[0].startTime, 6500, accuracy: 0.0001)
        XCTAssertEqual(movieSegments[0].endTime, 7000, accuracy: 0.0001)
        XCTAssertEqual(movieSegments[0].targetID, "tmdb:1726")

        let missing = try await client.fetchSegments(
            imdbID: "tt4044044",
            season: 1,
            episode: 1,
            targetID: nil
        )
        XCTAssertTrue(missing.isEmpty)
    }

    func testAniSkipMapsSkipTypesAndEncodesQuery() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.host, "api.aniskip.com")
            if request.url.path == "/v2/skip-times/404/1" {
                return .json("{\"found\":false,\"results\":[]}", status: 404)
            }
            XCTAssertEqual(request.url.path, "/v2/skip-times/9253/1")
            XCTAssertEqual(request.queryValues("types[]"), ["op", "ed", "recap"])
            XCTAssertEqual(request.queryValue("episodeLength"), "1470")
            return .json("""
            {
              "statusCode": 200,
              "found": true,
              "results": [
                {"interval":{"startTime":67.1,"endTime":157.1},"skipType":"op","skipId":"a","episodeLength":1470},
                {"interval":{"startTime":60,"endTime":150},"skipType":"mixed-op","skipId":"b","episodeLength":1470},
                {"interval":{"startTime":1331.713,"endTime":1421.713},"skipType":"ed","skipId":"c","episodeLength":1470},
                {"interval":{"startTime":1400,"endTime":1450},"skipType":"mixed-ed","skipId":"d","episodeLength":1470},
                {"interval":{"startTime":5,"endTime":9},"skipType":"recap","skipId":"e","episodeLength":1470},
                {"interval":{"startTime":1,"endTime":2},"skipType":"preview","skipId":"f","episodeLength":1470}
              ]
            }
            """)
        }

        let client = AniSkipClient(session: MockURLProtocol.makeSession())
        let segments = try await client.fetchSkipTimes(
            malID: 9253,
            episodeNumber: 1,
            episodeLength: 1470,
            targetID: "tmdb:9253:s1e1"
        )
        XCTAssertEqual(segments.count, 5)
        XCTAssertEqual(segments.map(\.kind), [.recap, .intro, .intro, .outro, .outro])
        XCTAssertEqual(segments.first?.startTime ?? 0, 5, accuracy: 0.0001)
        XCTAssertEqual(segments.first?.source, "AniSkip")
        XCTAssertEqual(segments.first?.targetID, "tmdb:9253:s1e1")
        XCTAssertEqual(segments[1].startTime, 60, accuracy: 0.0001)
        XCTAssertEqual(segments[3].startTime, 1331.713, accuracy: 0.001)

        let missing = try await client.fetchSkipTimes(
            malID: 404,
            episodeNumber: 1,
            episodeLength: 0,
            targetID: nil
        )
        XCTAssertTrue(missing.isEmpty)
    }

    func testResolverMergesIntroDBAniSkipAndEmbeddedChapters() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url.host {
            case "api.introdb.app":
                return .json("""
                {
                  "intro": {"start_sec": 2, "end_sec": 58, "confidence": 0.92},
                  "recap": {"start_sec": 10, "end_sec": 25, "confidence": 0.7},
                  "outro": {"start_sec": 1300, "end_sec": 1380}
                }
                """)
            case "api.aniskip.com":
                return .json("""
                {
                  "found": true,
                  "results": [
                    {"interval":{"startTime":5,"endTime":60},"skipType":"op"},
                    {"interval":{"startTime":8,"endTime":20},"skipType":"recap"},
                    {"interval":{"startTime":1350,"endTime":1420},"skipType":"ed"}
                  ]
                }
                """)
            default:
                return .json("{}", status: 404)
            }
        }

        let resolver = SkipSegmentResolver(
            introDB: IntroDBClient(session: MockURLProtocol.makeSession()),
            aniSkip: AniSkipClient(session: MockURLProtocol.makeSession())
        )
        let targetID = "tmdb:1396:s1e1"
        let embedded = [
            SkipSegment(kind: .intro, startTime: 1, endTime: 4, source: "Chapters"),
            SkipSegment(kind: .intro, startTime: 300, endTime: 320, source: "Chapters"),
            SkipSegment(kind: .outro, startTime: 2000, endTime: 1900, source: "Chapters")
        ]
        let segments = await resolver.resolve(
            imdbID: "tt0903747",
            malID: 5114,
            season: 1,
            episode: 1,
            isMovie: false,
            episodeLength: 1470,
            targetID: targetID,
            embeddedChapters: embedded
        )

        XCTAssertEqual(segments.count, 4)
        XCTAssertEqual(segments.map(\.kind), [.intro, .recap, .intro, .outro])
        XCTAssertEqual(segments.map(\.startTime), [1, 8, 300, 1300])
        XCTAssertTrue(segments.allSatisfy { $0.targetID == targetID })
        XCTAssertTrue(segments.allSatisfy(\.isValid))

        let mergedIntro = segments[0]
        XCTAssertEqual(mergedIntro.endTime, 60, accuracy: 0.0001)
        XCTAssertEqual(mergedIntro.source, "Chapters, IntroDB, AniSkip")
        XCTAssertEqual(mergedIntro.confidence ?? 0, 0.92, accuracy: 0.0001)

        let mergedRecap = segments[1]
        XCTAssertEqual(mergedRecap.startTime, 8, accuracy: 0.0001)
        XCTAssertEqual(mergedRecap.endTime, 25, accuracy: 0.0001)
        XCTAssertEqual(mergedRecap.source, "AniSkip, IntroDB")

        let mergedOutro = segments[3]
        XCTAssertEqual(mergedOutro.startTime, 1300, accuracy: 0.0001)
        XCTAssertEqual(mergedOutro.endTime, 1420, accuracy: 0.0001)
        XCTAssertEqual(mergedOutro.source, "IntroDB, AniSkip")
    }

    func testResolveForTitleAndEpisodeUsesCanonicalIDsAndRuntimeLength() async throws {
        MockURLProtocol.setHandler { request in
            if request.url.host == "api.aniskip.com" {
                return .json("{\"found\":false,\"results\":[]}")
            }
            return .json("{}")
        }
        let title = Title(
            tmdbID: 1396,
            externalIDs: ExternalIDs(imdbID: "tt0903747", malID: 5114),
            name: "Breaking Bad",
            kind: .series
        )
        let episode = Episode(
            titleID: title.id,
            seasonNumber: 2,
            episodeNumber: 3,
            name: "Bit by a Dead Bee",
            runtimeMinutes: 45
        )
        let resolver = SkipSegmentResolver(
            introDB: IntroDBClient(session: MockURLProtocol.makeSession()),
            aniSkip: AniSkipClient(session: MockURLProtocol.makeSession())
        )
        let segments = await resolver.resolve(for: title, episode: episode)
        XCTAssertTrue(segments.isEmpty)

        let introRequest = try XCTUnwrap(
            MockURLProtocol.requests.first(where: { $0.url.host == "api.introdb.app" })
        )
        XCTAssertEqual(introRequest.queryValue("imdb_id"), "tt0903747")
        XCTAssertEqual(introRequest.queryValue("season"), "2")
        XCTAssertEqual(introRequest.queryValue("episode"), "3")

        let aniRequest = try XCTUnwrap(
            MockURLProtocol.requests.first(where: { $0.url.host == "api.aniskip.com" })
        )
        XCTAssertEqual(aniRequest.url.path, "/v2/skip-times/5114/3")
        XCTAssertEqual(aniRequest.queryValue("episodeLength"), "2700")
    }

    func testResolverContinuesWhenOneServiceFails() async throws {
        MockURLProtocol.setHandler { request in
            if request.url.host == "api.introdb.app" {
                return .json("error", status: 500)
            }
            return .json("""
            {"found":true,"results":[{"interval":{"startTime":1000,"endTime":1050},"skipType":"ed"}]}
            """)
        }
        let resolver = SkipSegmentResolver(
            introDB: IntroDBClient(session: MockURLProtocol.makeSession()),
            aniSkip: AniSkipClient(session: MockURLProtocol.makeSession())
        )
        let segments = await resolver.resolve(
            imdbID: "tt0903747",
            malID: 5114,
            season: 1,
            episode: 1,
            isMovie: false,
            episodeLength: 0,
            targetID: "tmdb:1396:s1e1",
            embeddedChapters: []
        )
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.kind, .outro)
        XCTAssertEqual(segments.first?.startTime ?? 0, 1000, accuracy: 0.001)
        XCTAssertEqual(segments.first?.endTime ?? 0, 1050, accuracy: 0.001)
    }
}
