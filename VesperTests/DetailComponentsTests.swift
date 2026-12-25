import XCTest
@testable import Vesper

final class DetailComponentsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    private func torrent(
        id: String,
        quality: String,
        title: String,
        seeders: Int = 20,
        size: Int64? = nil,
        hdr: String? = nil,
        codec: String? = nil,
        audio: String? = nil,
        hash: String
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: title,
            source: .torrent(
                magnetURI: "magnet:?xt=urn:btih:\(hash)",
                infoHash: hash,
                fileIndex: nil,
                fileName: nil
            ),
            providerKind: .addon,
            providerID: "addon.test",
            quality: quality,
            seeders: seeders,
            sizeBytes: size,
            hdrFormat: hdr,
            codec: codec,
            audioFormat: audio
        )
    }

    private func direct(
        id: String,
        quality: String,
        title: String? = nil,
        size: Int64? = nil,
        provider: String = "addon.test"
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: title ?? "\(quality) Direct",
            source: .direct(url: URL(string: "https://cdn.example.com/\(id).mp4")!),
            providerKind: .addon,
            providerID: provider,
            quality: quality,
            sizeBytes: size
        )
    }

    private func ranked(
        _ streams: [Vesper.Stream],
        settings: AppSettings = AppSettings(),
        vpnActive: Bool = true
    ) -> [RankedStream] {
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isWiFi: true, isVPNActive: vpnActive)
        })
        return StreamRanker(networkGuard: guardInstance).rank(
            candidates: streams,
            settings: settings
        )
    }

    // MARK: - Trailer choice

    func testTrailerPickerChoosesOfficialYouTubeTrailer() {
        let videos = [
            TitleVideo(key: "vimeo", site: "Vimeo", type: "Trailer", official: true),
            TitleVideo(key: "teaser", site: "YouTube", type: "Teaser", official: true),
            TitleVideo(key: "trailer-unofficial", site: "YouTube", type: "Trailer", official: false),
            TitleVideo(key: "trailer-official", site: "YouTube", type: "Trailer", official: true),
            TitleVideo(key: "clip", site: "YouTube", type: "Clip", official: true)
        ]
        XCTAssertEqual(TrailerPicker.pick(from: videos)?.key, "trailer-official")

        // Official comes first even if an unofficial one was listed earlier.
        let reversed = [
            TitleVideo(key: "trailer-unofficial", site: "YouTube", type: "Trailer", official: false),
            TitleVideo(key: "trailer-official", site: "YouTube", type: "Trailer", official: true)
        ]
        XCTAssertEqual(TrailerPicker.pick(from: reversed)?.key, "trailer-official")
    }

    func testTrailerPickerReturnsNilWithoutYouTubeTrailer() {
        let videos = [
            TitleVideo(key: "teaser", site: "YouTube", type: "Teaser", official: true),
            TitleVideo(key: "trailer", site: "Vimeo", type: "Trailer", official: true)
        ]
        XCTAssertNil(TrailerPicker.pick(from: videos))

        let url = try? XCTUnwrap(TrailerPicker.embedURL(for: "abc123"))
        XCTAssertEqual(url?.host, "www.youtube-nocookie.com")
        XCTAssertTrue(url?.path.hasPrefix("/embed/abc123") == true)
        XCTAssertEqual(TrailerPicker.embedBaseURL.absoluteString, "https://www.youtube-nocookie.com")
        let html = TrailerPicker.embedHTML(for: "abc123") ?? ""
        XCTAssertTrue(html.contains("youtube-nocookie.com/embed/abc123"))
        XCTAssertTrue(html.contains("allowfullscreen"))
    }

    // MARK: - The three Streams

    func testTopThreePicksLastTimeBestPictureAndSmallestWithoutRepeats() throws {
        let streams = [
            torrent(id: "4k-hdr", quality: "2160p", title: "Movie 2160p HDR HEVC 5.1", seeders: 214, size: 310 * 1_048_576, hash: String(repeating: "a", count: 40)),
            direct(id: "direct-1080", quality: "1080p", title: "Movie 1080p H.264 5.1", size: 96 * 1_048_576),
            torrent(id: "4k-hevc", quality: "2160p", title: "Movie 2160p HEVC stereo", seeders: 30, size: 268 * 1_048_576, hash: String(repeating: "b", count: 40)),
            direct(id: "direct-720", quality: "720p", title: "Movie 720p H.264 stereo", size: 41 * 1_048_576)
        ]
        let allRanked = ranked(streams)
        let remembered = try XCTUnwrap(
            RememberedStream(
                stream: direct(id: "direct-1080", quality: "1080p", title: "Movie 1080p H.264 5.1", size: 96 * 1_048_576),
                titleID: "tmdb:1",
                episodeID: nil
            )
        )
        let choices = StreamTopThree.choose(
            from: allRanked,
            remembered: remembered,
            episodeID: nil
        )
        XCTAssertEqual(choices.map(\.title), ["Last time", "Best picture", "Smallest"])
        XCTAssertEqual(choices[0].ranked.stream.id, "direct-1080")
        XCTAssertEqual(StreamRowText.topQualityLabel(choices[1].ranked.stream), "4K HDR")
        XCTAssertEqual(choices[1].ranked.stream.id, "4k-hdr")
        XCTAssertEqual(choices[2].ranked.stream.id, "direct-720")
        XCTAssertEqual(StreamRowText.sizeLabel(choices[2].ranked.stream.sizeBytes), "41 MB")
        XCTAssertEqual(Set(choices.map(\.ranked.stream.id)).count, 3)
    }

    func testTopThreeUsesRecommendedWithoutRememberedAndFewerWhenFewer() {
        let fourK = torrent(id: "4k", quality: "2160p", title: "Movie 2160p HDR", size: 310 * 1_048_576, hash: String(repeating: "c", count: 40))
        let small = direct(id: "720", quality: "720p", title: "Movie 720p", size: 41 * 1_048_576)
        let options = ranked([fourK, small, direct(id: "480", quality: "480p", title: "Movie 480p", size: 20_000_000)])
        let choices = StreamTopThree.choose(from: options, remembered: nil, episodeID: nil)
        XCTAssertEqual(choices.map(\.title), ["Recommended", "Best picture", "Smallest"])
        XCTAssertEqual(Set(choices.map(\.ranked.stream.id)).count, 3)

        let two = ranked([fourK, small])
        let pair = StreamTopThree.choose(from: two, remembered: nil, episodeID: nil)
        XCTAssertEqual(pair.map(\.title), ["Recommended", "Best picture"])
        XCTAssertEqual(pair.map(\.ranked.stream.id), ["4k", "720"])

        let one = ranked([small])
        let single = StreamTopThree.choose(from: one, remembered: nil, episodeID: nil)
        XCTAssertEqual(single.map(\.title), ["Recommended"])
        XCTAssertEqual(single.map(\.ranked.stream.id), ["720"])

        let duplicatesPool = ranked([fourK, direct(id: "other-4k", quality: "2160p", title: "Movie 2160p", size: 400_000_000)])
        let duplicates = StreamTopThree.choose(from: duplicatesPool, remembered: nil, episodeID: nil)
        XCTAssertEqual(duplicates.count, 2)
        XCTAssertEqual(Set(duplicates.map(\.ranked.stream.id)).count, 2)
    }

    func testTopThreeSkipsBlockedTorrentsAndWebPages() {
        let vpnOnly = AppSettings(vpnOnlyP2P: true)
        let torrentStream = torrent(id: "torrent", quality: "2160p", title: "Movie 2160p HDR", size: 310 * 1_048_576, hash: String(repeating: "d", count: 40))
        let directStream = direct(id: "direct", quality: "1080p", title: "Movie 1080p", size: 96 * 1_048_576)
        let options = ranked([torrentStream, directStream], settings: vpnOnly, vpnActive: false)
        let choices = StreamTopThree.choose(from: options, remembered: nil, episodeID: nil)
        XCTAssertEqual(choices.map(\.ranked.stream.id), ["direct"])
        XCTAssertTrue(choices[0].ranked.isAllowed)
    }

    // MARK: - Row labels and filters

    func testStreamRowLabelsForQualityCodecSoundWaySizeAndBlock() {
        let fourK = torrent(
            id: "4k",
            quality: "2160p",
            title: "Movie 2160p HDR HEVC 5.1 sound",
            seeders: 214,
            size: 310 * 1_048_576,
            hdr: "HDR",
            codec: "HEVC",
            hash: String(repeating: "e", count: 40)
        )
        let fourKRanked = ranked([fourK])[0]
        XCTAssertEqual(StreamRowText.qualityLabel(fourK), "4K")
        XCTAssertEqual(StreamRowText.topQualityLabel(fourK), "4K HDR")
        XCTAssertEqual(StreamRowText.codecAndSoundLabel(for: fourK), "HDR, HEVC, 5.1 sound")
        XCTAssertEqual(StreamRowText.wayLabel(for: fourKRanked), "P2P, 214 seeders")
        XCTAssertEqual(StreamRowText.sizeLabel(fourK.sizeBytes), "310 MB")

        let hd = direct(
            id: "hd",
            quality: "1080p",
            title: "Movie 1080p H.264 stereo",
            size: 96 * 1_048_576
        )
        XCTAssertEqual(StreamRowText.qualityLabel(hd), "1080p")
        XCTAssertEqual(StreamRowText.codecAndSoundLabel(for: hd), "H.264, stereo")
        XCTAssertEqual(StreamRowText.wayLabel(for: ranked([hd])[0]), "Direct")
        XCTAssertEqual(StreamRowText.sizeLabel(hd.sizeBytes), "96 MB")
        XCTAssertEqual(StreamRowText.blockedLabel(.vpnRequired), "Needs your VPN on")
    }

    func testFilterChipOrderFollowsBoard() {
        XCTAssertEqual(
            StreamPickerFilter.allCases,
            [.all, .fourK, .hd1080, .hd720, .direct, .p2p, .downloaded]
        )
    }

    // MARK: - What Play will use

    func testPlaybackSummaryDescribesWhatPlayWillUse() {
        let empty = TitlePlaybackPlanner.summary(
            ranked: [],
            remembered: nil,
            episodeID: nil,
            isFinished: false,
            pendingSources: 2
        )
        XCTAssertFalse(empty.canPlay)
        XCTAssertTrue(empty.isWaiting)
        XCTAssertEqual(empty.statusText, "Still checking 2 sources…")

        let fourK = direct(id: "4k-direct", quality: "2160p", title: "Movie 4K Direct", size: 300_000_000)
        let options = ranked([fourK])
        let best = TitlePlaybackPlanner.summary(
            ranked: options,
            remembered: nil,
            episodeID: nil,
            isFinished: false,
            pendingSources: 1
        )
        XCTAssertTrue(best.canPlay)
        XCTAssertFalse(best.isRemembered)
        XCTAssertEqual(best.stream?.stream.id, "4k-direct")
        XCTAssertEqual(best.statusText, "Plays in 4K, direct")

        let remembered = RememberedStream(
            stream: fourK,
            titleID: "tmdb:1",
            episodeID: "tmdb:1:s1e1"
        )
        let last = TitlePlaybackPlanner.summary(
            ranked: options,
            remembered: remembered,
            episodeID: "tmdb:1:s1e1",
            isFinished: true,
            pendingSources: 0
        )
        XCTAssertTrue(last.isRemembered)
        XCTAssertEqual(last.statusText, "Uses the same stream as last time")

        let blocked = ranked(
            [torrent(id: "torrent", quality: "2160p", title: "Movie 2160p", size: 300_000_000, hash: String(repeating: "f", count: 40))],
            settings: AppSettings(vpnOnlyP2P: true),
            vpnActive: false
        )
        let vpn = TitlePlaybackPlanner.summary(
            ranked: blocked,
            remembered: nil,
            episodeID: nil,
            isFinished: true,
            pendingSources: 0
        )
        XCTAssertFalse(vpn.canPlay)
        XCTAssertEqual(vpn.statusText, "Needs your VPN on")

        let none = TitlePlaybackPlanner.summary(
            ranked: [],
            remembered: nil,
            episodeID: nil,
            isFinished: true,
            pendingSources: 0
        )
        XCTAssertFalse(none.canPlay)
        XCTAssertEqual(none.statusText, "No streams found")
    }

    // MARK: - TMDB details extras

    func testTitleDetailsReadsTrailerCreditsCollectionCountriesAndLanguages() async throws {
        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.path, "/3/movie/42")
            return .json("""
            {
              "id": 42,
              "title": "Cosmos Laundromat",
              "release_date": "2015-06-24",
              "runtime": 12,
              "genres": [{"id": 14, "name": "Fantasy"}],
              "belongs_to_collection": {"id": 900, "name": "Blender Collection"},
              "production_companies": [{"id": 7, "name": "Blender Studio"}],
              "production_countries": [{"iso_3166_1": "NL", "name": "Netherlands"}],
              "spoken_languages": [{"iso_639_1": "en", "name": "English", "english_name": "English"}],
              "credits": {
                "cast": [{"id": 1, "name": "Pierre Bokma", "character": "Franck", "order": 0}],
                "crew": [
                  {"id": 2, "name": "Mathieu Auvray", "job": "Director"},
                  {"id": 3, "name": "Esther Wouda", "job": "Writer"}
                ]
              },
              "videos": {
                "results": [
                  {"site": "Vimeo", "type": "Trailer", "key": "vimeo-no", "official": true},
                  {"site": "Vimeo", "type": "Trailer", "key": "vimeo-only"},
                  {"site": "YouTube", "type": "Trailer", "key": "test-key", "official": true}
                ]
              },
              "images": {"logos": [{"file_path": "/logo.png", "iso_639_1": "en", "width": 400, "height": 100}]}
            }
            """)
        }
        let client = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "test-key",
            responseCache: TMDBResponseCache(diskDirectory: nil),
            networkPathObserver: nil
        )
        let details = try await client.titleDetails(tmdbID: 42, kind: .movie)
        XCTAssertEqual(details.trailerYouTubeKey, "test-key")
        XCTAssertEqual(details.videos.map(\.key), ["vimeo-no", "vimeo-only", "test-key"])
        XCTAssertEqual(details.directors.map(\.name), ["Mathieu Auvray"])
        XCTAssertEqual(details.writers.map(\.name), ["Esther Wouda"])
        XCTAssertEqual(details.collection, TitleCollection(id: 900, name: "Blender Collection"))
        XCTAssertEqual(details.productionCompanies.map(\.name), ["Blender Studio"])
        XCTAssertEqual(details.countries, ["Netherlands"])
        XCTAssertEqual(details.languages, ["English"])
        XCTAssertEqual(details.cast.first?.character, "Franck")
    }

    func testTMDBCollectionAndCompanyDiscoverRequests() async throws {
        MockURLProtocol.setHandler { request in
            switch request.path {
            case "/3/collection/900":
                return .json("""
                {"id": 900, "name": "Blender Collection", "parts":[
                  {"id": 100, "title": "Coffee Run", "release_date": "2020-01-01", "poster_path": "/c.jpg"},
                  {"id": 101, "title": "Glass Half", "release_date": "2015-01-01", "poster_path": "/g.jpg"}
                ]}
                """)
            case "/3/discover/movie":
                XCTAssertEqual(request.queryValue("with_companies"), "7")
                XCTAssertEqual(request.queryValue("page"), "2")
                return .json("""
                {"results":[{"id": 102, "title": "Big Buck Bunny", "release_date": "2008-05-20"}]}
                """)
            default:
                return .json("{}", status: 404)
            }
        }
        let client = TMDBClient(
            session: MockURLProtocol.makeSession(),
            apiKey: "test-key",
            responseCache: TMDBResponseCache(diskDirectory: nil),
            networkPathObserver: nil
        )
        let parts = try await client.collectionTitles(collectionID: 900)
        XCTAssertEqual(parts.map(\.title.name), ["Coffee Run", "Glass Half"])
        XCTAssertEqual(parts.first?.title.kind, .movie)
        let company = try await client.discover(
            kind: .movie,
            companyIDs: [7],
            sortBy: "popularity.desc",
            voteCountMinimum: 0,
            page: 2
        )
        XCTAssertEqual(company.map(\.title.name), ["Big Buck Bunny"])
    }

    func testOldTitleDetailsWithoutNewFieldsStillDecodes() throws {
        let json = """
        {
          "title": {
            "tmdbID": 550,
            "externalIDs": {},
            "name": "Fight Club",
            "kind": "movie",
            "overview": "Club.",
            "genres": [],
            "releaseDate": "1999-10-15"
          },
          "cast": [],
          "seasons": []
        }
        """
        let details = try JSONDecoder().decode(TitleDetails.self, from: Data(json.utf8))
        XCTAssertEqual(details.title.name, "Fight Club")
        XCTAssertTrue(details.directors.isEmpty)
        XCTAssertTrue(details.videos.isEmpty)
        XCTAssertNil(details.collection)
        XCTAssertNil(details.lastAirDate)
    }
}
