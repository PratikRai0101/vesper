import XCTest
@testable import Vesper

final class StremioAddonClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func makeClient(timeout: TimeInterval = 8) -> StremioAddonClient {
        StremioAddonClient(
            session: MockURLProtocol.makeSession(),
            perAddonTimeout: timeout
        )
    }

    func testManifestParsingNormalizesBaseURLAndResources() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertTrue(
                request.path == "/manifest.json" || request.path == "/sub/manifest.json",
                "Unexpected manifest path: \(request.path)"
            )
            return .json("""
            {
              "id": "com.example.addon",
              "version": "1.2.3",
              "name": "Example Addon",
              "description": "Streams and catalogs.",
              "resources": ["catalog", {"name": "stream", "types": ["movie"]}, "meta"],
              "types": ["movie", "series"],
              "catalogs": [
                {"id": "top", "type": "movie", "name": "Top Movies"},
                {"id": "trending", "type": "series"}
              ]
            }
            """)
        }

        let client = makeClient()
        let addon = try await client.fetchManifest(
            from: URL(string: "https://addon.example.com")!
        )
        XCTAssertEqual(addon.id, "com.example.addon")
        XCTAssertEqual(addon.name, "Example Addon")
        XCTAssertEqual(addon.version, "1.2.3")
        XCTAssertEqual(addon.description, "Streams and catalogs.")
        XCTAssertEqual(addon.resources, ["catalog", "stream", "meta"])
        XCTAssertEqual(addon.types, ["movie", "series"])
        XCTAssertEqual(addon.catalogs.count, 2)
        XCTAssertEqual(addon.catalogs[0].id, "top")
        XCTAssertEqual(addon.catalogs[0].name, "Top Movies")
        XCTAssertEqual(addon.manifestURL.absoluteString, "https://addon.example.com/manifest.json")
        XCTAssertTrue(addon.isEnabled)
        XCTAssertEqual(MockURLProtocol.requests.first?.path, "/manifest.json")

        let explicit = URL(string: "https://addon.example.com/sub/manifest.json?token=abc")!
        let addon2 = try await client.fetchManifest(from: explicit)
        XCTAssertEqual(addon2.manifestURL, explicit)
        XCTAssertEqual(MockURLProtocol.requests.last?.url.absoluteString, explicit.absoluteString)

        let baseWithPath = try await client.fetchManifest(
            from: URL(string: "https://addon.example.com/sub")!
        )
        XCTAssertEqual(
            baseWithPath.manifestURL.absoluteString,
            "https://addon.example.com/sub/manifest.json"
        )
    }

    func testCatalogExtraPathEncodingAndMetaParsing() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url.host, "addon.example.com")
            return .json("""
            {"metas":[
              {
                "id":"tt0137523",
                "type":"movie",
                "name":"Fight Club",
                "poster":"https://images.example.com/fc.jpg",
                "background":"https://images.example.com/fc-bg.jpg",
                "description":"Fight Club description",
                "releaseInfo":"1999",
                "imdbRating":"8.4",
                "genres":["Drama","Thriller"]
              }
            ]}
            """)
        }

        let addon = Addon(
            id: "com.example.addon",
            name: "Example",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!
        )
        let client = makeClient()
        let metas = try await client.fetchCatalog(
            addon: addon,
            type: "movie",
            catalogID: "top",
            extra: ["search": "game of thrones", "skip": "100"]
        )
        XCTAssertEqual(metas.count, 1)
        let meta = try XCTUnwrap(metas.first)
        XCTAssertEqual(meta.id, "tt0137523")
        XCTAssertEqual(meta.type, "movie")
        XCTAssertEqual(meta.name, "Fight Club")
        XCTAssertEqual(meta.poster?.absoluteString, "https://images.example.com/fc.jpg")
        XCTAssertEqual(meta.imdbRating ?? 0, 8.4, accuracy: 0.001)
        XCTAssertEqual(meta.genres, ["Drama", "Thriller"])

        let request = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(
            request.percentEncodedPath,
            "/catalog/movie/top/search=game%20of%20thrones&skip=100.json"
        )
    }

    func testMetaFetchAndMissingMeta() async throws {
        MockURLProtocol.setHandler { request in
            if request.path == "/meta/series/tt0903747.json" {
                return .json("""
                {"meta":{
                  "id":"tt0903747",
                  "type":"series",
                  "name":"Breaking Bad",
                  "poster":"https://images.example.com/bb.jpg",
                  "logo":"https://images.example.com/bb-logo.png",
                  "description":"Chemistry.",
                  "releaseInfo":"2008-2013",
                  "imdbRating":"9.5",
                  "genres":["Drama"],
                  "videos":[
                    {"id":"tt0903747:1:1","season":1,"episode":1,"title":"Pilot","overview":"First","thumbnail":"https://images.example.com/e1.jpg"}
                  ]
                }}
                """)
            }
            return .json("{}", status: 404)
        }
        let addon = Addon(
            id: "com.example.addon",
            name: "Example",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!
        )
        let client = makeClient()
        let meta = try await client.fetchMeta(addon: addon, type: "series", id: "tt0903747")
        XCTAssertEqual(meta?.name, "Breaking Bad")
        XCTAssertEqual(meta?.imdbRating ?? 0, 9.5, accuracy: 0.001)
        XCTAssertEqual(meta?.videos.count, 1)
        XCTAssertEqual(meta?.videos.first?.season, 1)
        XCTAssertEqual(meta?.videos.first?.episode, 1)

        let missing = try await client.fetchMeta(addon: addon, type: "series", id: "tt404")
        XCTAssertNil(missing)
    }

    func testStreamsParseDirectProxyHeadersAndTorrentMagnetAndBadges() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.path, "/stream/movie/tt0137523.json")
            return .json("""
            {"streams":[
              {
                "url":"https://cdn.example.com/fight-club.mkv",
                "name":"1080p HDR10 HEVC Atmos",
                "title":"Fight Club",
                "description":"👤 123 💾 14.2 GB",
                "behaviorHints":{
                  "proxyHeaders":{"request":{"Referer":"https://ref.example.com/","Authorization":"Bearer stream-token"}}
                }
              },
              {
                "infoHash":"0123456789abcdef0123456789abcdef01234567",
                "fileIdx":1,
                "name":"4K Dolby Vision",
                "title":"Movie.2024.2160p.DV.mkv",
                "description":"S: 42",
                "sources":["tracker:udp://tracker.example:1337/announce","dht:abcdef"],
                "behaviorHints":{"filename":"Movie.2024.2160p.DV.mkv","videoSize":25000000000}
              },
              {
                "name":"Nothing playable"
              }
            ]}
            """)
        }

        let addon = Addon(
            id: "com.example.addon",
            name: "Example",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
            resources: ["stream"]
        )
        let client = makeClient()
        let streams = try await client.fetchStreams(addon: addon, type: "movie", id: "tt0137523")
        XCTAssertEqual(streams.count, 2)

        let direct = streams[0]
        XCTAssertEqual(direct.source, .direct(url: URL(string: "https://cdn.example.com/fight-club.mkv")!))
        XCTAssertEqual(direct.providerKind, .addon)
        XCTAssertEqual(direct.providerID, "com.example.addon")
        XCTAssertEqual(direct.quality, "1080p")
        XCTAssertEqual(direct.hdrFormat, "HDR10")
        XCTAssertEqual(direct.codec, "HEVC")
        XCTAssertEqual(direct.audioFormat, "Atmos")
        XCTAssertEqual(direct.seeders, 123)
        let expectedSize = Int64((14.2 * 1_073_741_824.0).rounded())
        XCTAssertEqual(direct.sizeBytes, expectedSize)
        XCTAssertEqual(direct.headers["Referer"], "https://ref.example.com/")
        XCTAssertEqual(direct.headers["Authorization"], "Bearer stream-token")
        XCTAssertEqual(direct.title, "Fight Club")

        let torrent = streams[1]
        XCTAssertTrue(torrent.isTorrent)
        XCTAssertEqual(torrent.quality, "2160p")
        XCTAssertEqual(torrent.hdrFormat, "Dolby Vision")
        XCTAssertEqual(torrent.seeders, 42)
        XCTAssertEqual(torrent.sizeBytes, 25_000_000_000)
        XCTAssertEqual(torrent.title, "Movie.2024.2160p.DV.mkv")
        guard case .torrent(let magnet, let infoHash, let fileIndex, let fileName) = torrent.source else {
            XCTFail("Expected torrent source")
            return
        }
        XCTAssertEqual(
            magnet,
            "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&tr=udp%3A%2F%2Ftracker.example%3A1337%2Fannounce"
        )
        XCTAssertEqual(infoHash, "0123456789abcdef0123456789abcdef01234567")
        XCTAssertEqual(fileIndex, 1)
        XCTAssertEqual(fileName, "Movie.2024.2160p.DV.mkv")
        XCTAssertNotEqual(direct.id, torrent.id)
    }

    func testSubtitlesPathWithVideoHashAndSizeAndMissingResponse() async throws {
        MockURLProtocol.setHandler { request in
            if request.percentEncodedPath.contains("videoHash=abc123&videoSize=1632335363") {
                return .json("""
                {"subtitles":[
                  {"url":"https://subs.example.com/en.vtt","lang":"en","id":"en-1"},
                  {"url":"https://subs.example.com/es.vtt","lang":"es"},
                  {"url":"not a url","lang":"xx"}
                ]}
                """)
            }
            return .json("{}", status: 404)
        }

        let addon = Addon(
            id: "com.example.subs",
            name: "Subs",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
            resources: ["subtitles"]
        )
        let client = makeClient()
        let subtitles = try await client.fetchSubtitles(
            addon: addon,
            type: "movie",
            id: "tt10366206",
            videoHash: "abc123",
            videoSize: 1_632_335_363
        )
        XCTAssertEqual(subtitles.count, 2)
        XCTAssertEqual(subtitles[0].url.absoluteString, "https://subs.example.com/en.vtt")
        XCTAssertEqual(subtitles[0].language, "en")
        XCTAssertEqual(subtitles[0].label, "en")
        XCTAssertEqual(subtitles[1].language, "es")

        let request = try XCTUnwrap(MockURLProtocol.requests.first)
        XCTAssertEqual(
            request.percentEncodedPath,
            "/subtitles/movie/tt10366206/videoHash=abc123&videoSize=1632335363.json"
        )

        let missing = try await client.fetchSubtitles(
            addon: addon,
            type: "movie",
            id: "tt404",
            videoHash: nil,
            videoSize: nil
        )
        XCTAssertTrue(missing.isEmpty)
    }

    func testParallelStreamFanOutTimesOutSlowAddonAndSkipsFailure() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url.host {
            case "fast.example.com":
                return .json("""
                {"streams":[{"url":"https://cdn.example.com/fast.mkv","name":"720p","title":"Fast"}]}
                """)
            case "slow.example.com":
                return .json(
                    "{\"streams\":[{\"url\":\"https://cdn.example.com/slow.mkv\"}]}",
                    delay: 2.0
                )
            case "fail.example.com":
                return .json("boom", status: 500)
            default:
                return .json("{}", status: 404)
            }
        }

        let makeAddon: (String) -> Addon = { host in
            Addon(
                id: host,
                name: host,
                manifestURL: URL(string: "https://\(host)/manifest.json")!,
                resources: ["stream"]
            )
        }
        let addons = [
            makeAddon("slow.example.com"),
            makeAddon("fail.example.com"),
            makeAddon("fast.example.com")
        ]
        let client = makeClient(timeout: 0.15)
        let started = Date()
        let streams = await client.fetchStreams(from: addons, type: "movie", id: "tt1")
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThan(elapsed, 1.0)
        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams.first?.providerID, "fast.example.com")
        XCTAssertEqual(streams.first?.source, .direct(url: URL(string: "https://cdn.example.com/fast.mkv")!))
    }

    func testParallelSubtitleFanOutTimesOutSlowAddon() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url.host {
            case "fast-subs.example.com":
                return .json("""
                {"subtitles":[{"url":"https://subs.example.com/en.vtt","lang":"en"}]}
                """)
            case "slow-subs.example.com":
                return .json("""
                {"subtitles":[{"url":"https://subs.example.com/slow.vtt","lang":"fr"}]}
                """, delay: 2.0)
            default:
                return .json("{}", status: 404)
            }
        }
        let addons = [
            Addon(
                id: "slow",
                name: "Slow",
                manifestURL: URL(string: "https://slow-subs.example.com/manifest.json")!,
                resources: ["subtitles"]
            ),
            Addon(
                id: "fast",
                name: "Fast",
                manifestURL: URL(string: "https://fast-subs.example.com/manifest.json")!,
                resources: ["subtitles"]
            )
        ]
        let client = makeClient(timeout: 0.15)
        let started = Date()
        let subtitles = await client.fetchSubtitles(
            from: addons,
            type: "movie",
            id: "tt1",
            videoHash: "abc",
            videoSize: 1234
        )
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 1.0)
        XCTAssertEqual(subtitles.map(\.language), ["en"])
    }
}
