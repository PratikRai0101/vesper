import XCTest
@testable import Vesper

@MainActor
final class StreamAggregatorAndRankerTests: XCTestCase {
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

    private func hexHash(_ character: Character) -> String {
        String(repeating: String(character), count: 40)
    }

    func testAV1RanksLastOfItsResolutionWithoutAHardwareDecoder() {
        func score(_ codec: String, _ quality: String, hardware: Bool) -> Int {
            StreamRanker.score(
                stream: Stream(
                    id: codec + quality,
                    source: .direct(url: URL(string: "https://cdn.example.com/video.mkv")!),
                    quality: quality,
                    hdrFormat: codec == "AV1" ? "HDR" : nil,
                    codec: codec
                ),
                isLocalDownload: false,
                decodesAV1InHardware: hardware
            )
        }

        XCTAssertLessThan(score("AV1", "1080p", hardware: false), score("H.264", "1080p", hardware: false))
        XCTAssertGreaterThan(score("AV1", "1080p", hardware: false), score("HEVC", "720p", hardware: false))
        XCTAssertGreaterThan(score("AV1", "1080p", hardware: true), score("H.264", "1080p", hardware: true))
    }

    private func allowAllGuard() -> P2PNetworkGuard {
        P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isWiFi: true, isVPNActive: true)
        })
    }

    func testAggregatorEmitsIncrementalBatchesFromLocalAddonAndPlugin() async throws {
        let downloadsDirectory = try makeDirectory("downloads")
        let pluginCache = try makeDirectory("plugins")
        let storeDirectory = try makeDirectory("store")
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )

        let localFile = downloadsDirectory.appendingPathComponent("local-movie.mkv")
        try Data("local-video-bytes".utf8).write(to: localFile)
        try await profileManager.upsertDownload(
            DownloadItem(
                id: "local-dl",
                titleID: "tmdb:550",
                episodeID: nil,
                displayName: "Movie.2024.2160p.HDR.mkv",
                outputPath: localFile.path,
                totalBytes: 123,
                downloadedBytes: 123,
                state: .completed,
                completedAt: Date()
            )
        )

        let addon = Addon(
            id: "addon.one",
            name: "Addon One",
            manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
            resources: ["stream"],
            types: ["movie"],
            isEnabled: true
        )
        try await profileManager.upsertAddon(addon)

        let disabledAddon = Addon(
            id: "addon.disabled",
            name: "Disabled",
            manifestURL: URL(string: "https://disabled.example.com/manifest.json")!,
            resources: ["stream"],
            types: ["movie"],
            isEnabled: false
        )
        try await profileManager.upsertAddon(disabledAddon)

        let pluginRepositoryManager = PluginRepositoryManager(
            session: MockURLProtocol.makeSession(),
            cacheDirectory: pluginCache
        )
        let pluginScript = #"""
        module.exports = {
          getStreams: async function() {
            return [
              {
                url: 'https://cdn.example.com/plugin-1080.mkv',
                title: 'Plugin 1080p HDR',
                quality: '1080p'
              }
            ];
          }
        };
        """#
        try pluginRepositoryManager.saveScript(Data(pluginScript.utf8), for: "plugin.one")
        let plugin = Plugin(
            id: "plugin.one",
            name: "Plugin One",
            scriptURL: URL(string: "https://plugins.example.com/plugin.one.js")!,
            isEnabled: true
        )
        try await profileManager.upsertPlugin(plugin)
        let disabledPlugin = Plugin(
            id: "plugin.disabled",
            name: "Disabled Plugin",
            scriptURL: URL(string: "https://plugins.example.com/disabled.js")!,
            isEnabled: false
        )
        try await profileManager.upsertPlugin(disabledPlugin)

        MockURLProtocol.setHandler { request in
            XCTAssertEqual(request.path, "/stream/movie/tt0137523.json")
            return MockURLProtocol.Stub.json(
                """
                {"streams":[{
                  "url":"https://cdn.example.com/addon-1080.mkv",
                  "name":"1080p",
                  "title":"Addon Stream 1080p"
                }]}
                """,
                delay: 0.05
            )
        }

        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let downloadManager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: keepAlive,
            downloadsDirectory: downloadsDirectory
        )
        XCTAssertEqual(downloadManager.downloads.count, 1)

        let aggregator = StreamAggregator(
            profileManager: profileManager,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            pluginRuntime: JSPluginRuntime(session: MockURLProtocol.makeSession(), timeout: 2),
            pluginRepositoryManager: pluginRepositoryManager,
            downloadManager: downloadManager,
            perSourceTimeout: 2
        )
        let title = Title(
            tmdbID: 550,
            externalIDs: ExternalIDs(imdbID: "tt0137523"),
            name: "Fight Club",
            kind: .movie
        )

        var batches: [StreamBatch] = []
        for await batch in aggregator.streams(for: title) {
            batches.append(batch)
        }

        XCTAssertEqual(batches.count, 4)
        let first = try XCTUnwrap(batches.first)
        XCTAssertEqual(first.source, .localDownload)
        XCTAssertFalse(first.isFinal)
        XCTAssertEqual(first.streams.count, 1)
        XCTAssertEqual(first.streams.first?.id, "download:local-dl")
        XCTAssertEqual(first.streams.first?.source, .direct(url: localFile))

        let addonBatch = try XCTUnwrap(batches.first(where: { $0.source == .addon(id: "addon.one") }))
        XCTAssertEqual(addonBatch.streams.count, 1)
        XCTAssertEqual(
            addonBatch.streams.first?.source,
            .direct(url: URL(string: "https://cdn.example.com/addon-1080.mkv")!)
        )
        XCTAssertFalse(batches.contains(where: { $0.source == .addon(id: "addon.disabled") }))

        let pluginBatch = try XCTUnwrap(batches.first(where: { $0.source == .plugin(id: "plugin.one") }))
        XCTAssertEqual(pluginBatch.streams.count, 1)
        XCTAssertEqual(
            pluginBatch.streams.first?.source,
            .direct(url: URL(string: "https://cdn.example.com/plugin-1080.mkv")!)
        )
        XCTAssertEqual(pluginBatch.streams.first?.quality, "1080p")
        XCTAssertFalse(batches.contains(where: { $0.source == .plugin(id: "plugin.disabled") }))

        let last = try XCTUnwrap(batches.last)
        XCTAssertTrue(last.isFinal)
        XCTAssertEqual(last.source, .completion)
        XCTAssertTrue(last.streams.isEmpty)
    }

    func testRankerDeduplicatesAndPrefersRicherCopy() {
        let ranker = StreamRanker(networkGuard: allowAllGuard())
        let directURL = URL(string: "https://cdn.example.com/movie.mkv")!
        let sparseDirect = Vesper.Stream(
            id: "direct-sparse",
            source: .direct(url: directURL)
        )
        let richDirect = Vesper.Stream(
            id: "direct-rich",
            title: "Movie 1080p HDR10 HEVC",
            source: .direct(url: directURL),
            providerKind: .addon,
            providerID: "addon.one",
            quality: "1080p",
            sizeBytes: 4_000_000_000,
            hdrFormat: "HDR10",
            codec: "HEVC"
        )
        let directRanked = ranker.rank(
            candidates: [sparseDirect, richDirect],
            settings: AppSettings()
        )
        XCTAssertEqual(directRanked.count, 1)
        XCTAssertEqual(directRanked.first?.stream.id, "direct-rich")
        XCTAssertEqual(directRanked.first?.stream.quality, "1080p")
        XCTAssertEqual(directRanked.first?.stream.hdrFormat, "HDR10")
        XCTAssertEqual(directRanked.first?.stream.codec, "HEVC")

        let hash = hexHash("a")
        let sparseTorrent = TorrentTestSupport.torrentStream(
            id: "torrent-sparse",
            infoHash: hash,
            fileIndex: 0,
            quality: nil,
            seeders: 5
        )
        let richTorrent = TorrentTestSupport.torrentStream(
            id: "torrent-rich",
            infoHash: hash,
            fileIndex: 0,
            quality: "2160p",
            seeders: 80,
            sizeBytes: 15_000_000_000
        )
        var richCopy = richTorrent
        richCopy.title = "Movie 2160p Dolby Vision"
        richCopy.hdrFormat = "Dolby Vision"
        richCopy.codec = "HEVC"
        richCopy.audioFormat = "Atmos"
        let otherFile = TorrentTestSupport.torrentStream(
            id: "torrent-other-file",
            infoHash: hash,
            fileIndex: 1,
            quality: "1080p",
            seeders: 20
        )

        let torrentRanked = ranker.rank(
            candidates: [sparseTorrent, richCopy, otherFile],
            settings: AppSettings()
        )
        XCTAssertEqual(torrentRanked.count, 2, "Same infoHash+fileIndex dedupes, different fileIndex stays")
        let fileZero = torrentRanked.first(where: {
            if case .torrent(_, _, let index, _) = $0.stream.source { return index == 0 }
            return false
        })
        XCTAssertEqual(fileZero?.stream.id, "torrent-rich")
        XCTAssertEqual(fileZero?.stream.quality, "2160p")
        XCTAssertEqual(fileZero?.stream.hdrFormat, "Dolby Vision")
        XCTAssertEqual(fileZero?.stream.seeders, 80)
        XCTAssertTrue(torrentRanked.contains(where: { $0.stream.id == "torrent-other-file" }))
    }

    func testRankerOrdersLocalThenResolutionHDRAndSeeders() {
        let ranker = StreamRanker(networkGuard: allowAllGuard())
        let localURL = URL(fileURLWithPath: "/tmp/Vesper/Downloads/local.mkv")
        let local = Vesper.Stream(
            id: "download:local-1",
            title: "Local 1080p",
            source: .direct(url: localURL),
            providerKind: nil,
            providerID: "download:local-1",
            quality: "1080p",
            sizeBytes: 2_000_000_000
        )
        let uhdHDR = TorrentTestSupport.torrentStream(
            id: "uhd-hdr",
            infoHash: hexHash("1"),
            fileIndex: 0,
            quality: "2160p",
            seeders: 80,
            sizeBytes: 15_000_000_000
        )
        var uhdHDRCopy = uhdHDR
        uhdHDRCopy.title = "Movie 2160p Dolby Vision"
        uhdHDRCopy.hdrFormat = "Dolby Vision"
        uhdHDRCopy.codec = "HEVC"
        uhdHDRCopy.audioFormat = "Atmos"

        var uhdSDR = TorrentTestSupport.torrentStream(
            id: "uhd-sdr",
            infoHash: hexHash("2"),
            fileIndex: 0,
            quality: "2160p",
            seeders: 80,
            sizeBytes: 15_000_000_000
        )
        uhdSDR.title = "Movie 2160p"
        let hd1080 = TorrentTestSupport.torrentStream(
            id: "hd-1080",
            infoHash: hexHash("3"),
            fileIndex: 0,
            quality: "1080p",
            seeders: 100,
            sizeBytes: 4_000_000_000
        )
        let direct1080 = Vesper.Stream(
            id: "direct-1080",
            title: "Direct 1080p",
            source: .direct(url: URL(string: "https://cdn.example.com/1080.mkv")!),
            providerKind: .addon,
            providerID: "addon.one",
            quality: "1080p",
            sizeBytes: 3_000_000_000
        )
        let hd720 = TorrentTestSupport.torrentStream(
            id: "hd-720",
            infoHash: hexHash("4"),
            fileIndex: 0,
            quality: "720p",
            seeders: 100,
            sizeBytes: 2_000_000_000
        )
        let sd480 = TorrentTestSupport.torrentStream(
            id: "sd-480",
            infoHash: hexHash("5"),
            fileIndex: 0,
            quality: "480p",
            seeders: 100,
            sizeBytes: 700_000_000
        )

        let ranked = ranker.rank(
            candidates: [sd480, hd720, direct1080, hd1080, uhdSDR, uhdHDRCopy, local],
            settings: AppSettings()
        )
        let ids = ranked.map(\.stream.id)
        XCTAssertEqual(ids.first, "download:local-1")
        XCTAssertTrue(ranked.first?.isLocalDownload == true)
        XCTAssertLessThan(ids.firstIndex(of: "uhd-hdr")!, ids.firstIndex(of: "uhd-sdr")!)
        XCTAssertLessThan(ids.firstIndex(of: "uhd-sdr")!, ids.firstIndex(of: "hd-1080")!)
        XCTAssertLessThan(ids.firstIndex(of: "hd-1080")!, ids.firstIndex(of: "direct-1080")!)
        XCTAssertLessThan(ids.firstIndex(of: "direct-1080")!, ids.firstIndex(of: "hd-720")!)
        XCTAssertLessThan(ids.firstIndex(of: "hd-720")!, ids.firstIndex(of: "sd-480")!)
        XCTAssertTrue(ranked.allSatisfy { $0.guardDecision == .allowed })
        XCTAssertEqual(ranker.pickAutoPlayStream(from: ranked)?.stream.id, "download:local-1")
    }

    func testInstantAutoPlaySkipsVPNAndWiFiBlockedTorrents() {
        let uhdHDR = TorrentTestSupport.torrentStream(
            id: "uhd-torrent",
            infoHash: hexHash("7"),
            fileIndex: 0,
            quality: "2160p",
            seeders: 120,
            sizeBytes: 15_000_000_000
        )
        var uhdHDRCopy = uhdHDR
        uhdHDRCopy.title = "Movie 2160p Dolby Vision"
        uhdHDRCopy.hdrFormat = "Dolby Vision"
        let direct1080 = Vesper.Stream(
            id: "direct-1080",
            title: "Direct 1080p",
            source: .direct(url: URL(string: "https://cdn.example.com/movie-1080.mkv")!),
            providerKind: .addon,
            providerID: "addon.one",
            quality: "1080p",
            sizeBytes: 3_000_000_000
        )

        let noVPNGuard = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true, isVPNActive: false)
        })
        let noVPNRanker = StreamRanker(networkGuard: noVPNGuard)
        let vpnSettings = AppSettings(vpnOnlyP2P: true)
        let noVPNRanked = noVPNRanker.rank(
            candidates: [direct1080, uhdHDRCopy],
            settings: vpnSettings
        )
        XCTAssertEqual(noVPNRanked.count, 2)
        let blockedTorrent = noVPNRanked.first(where: { $0.stream.id == "uhd-torrent" })
        XCTAssertNotNil(blockedTorrent)
        XCTAssertEqual(blockedTorrent?.guardDecision, .blocked(.vpnRequired))
        XCTAssertEqual(
            noVPNRanker.pickAutoPlayStream(from: noVPNRanked)?.stream.id,
            "direct-1080"
        )

        let vpnGuard = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: true,
                activeVPNInterfaces: ["utun4"]
            )
        })
        let vpnRanker = StreamRanker(networkGuard: vpnGuard)
        let vpnRanked = vpnRanker.rank(
            candidates: [direct1080, uhdHDRCopy],
            settings: vpnSettings
        )
        XCTAssertEqual(vpnRanked.first?.stream.id, "uhd-torrent")
        XCTAssertEqual(vpnRanker.pickAutoPlayStream(from: vpnRanked)?.stream.id, "uhd-torrent")

        let cellularGuard = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isCellular: true, isWiFi: false, isVPNActive: false)
        })
        let cellularRanker = StreamRanker(networkGuard: cellularGuard)
        let wifiSettings = AppSettings(wifiOnlyP2P: true)
        let cellularRanked = cellularRanker.rank(
            candidates: [direct1080, uhdHDRCopy],
            settings: wifiSettings
        )
        let blockedCellularTorrent = cellularRanked.first(where: { $0.stream.id == "uhd-torrent" })
        XCTAssertEqual(blockedCellularTorrent?.guardDecision, .blocked(.wifiRequired))
        XCTAssertEqual(
            cellularRanker.pickAutoPlayStream(from: cellularRanked)?.stream.id,
            "direct-1080"
        )
    }
}
