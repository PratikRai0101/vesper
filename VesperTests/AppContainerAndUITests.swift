import XCTest
@testable import Vesper

@MainActor
final class AppContainerAndUITests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() async throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = try TorrentTestSupport.makeTemporaryDirectory(label)
        temporaryDirectories.append(directory)
        return directory
    }

    private func waitUntil(
        timeout: TimeInterval = 1.5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func allowAllGuard(isVPNActive: Bool = true) -> P2PNetworkGuard {
        P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: isVPNActive,
                activeVPNInterfaces: isVPNActive ? ["utun4"] : []
            )
        })
    }

    private func makeContainer(
        storeDirectory: URL? = nil,
        downloadsDirectory: URL? = nil,
        cacheDirectory: URL? = nil,
        engine: FakeTorrentEngine = FakeTorrentEngine(),
        keepAlive: BackgroundDownloadKeepAlive,
        guardInstance: P2PNetworkGuard? = nil
    ) async throws -> AppContainer {
        let storeDir = try storeDirectory ?? makeDirectory("store")
        let downloadsDir = try downloadsDirectory ?? makeDirectory("downloads")
        let cacheDir = try cacheDirectory ?? makeDirectory("cache")
        let container = AppContainer(
            localStore: LocalStore(baseDirectory: storeDir),
            torrentEngine: engine,
            backgroundKeepAlive: keepAlive,
            p2pGuard: guardInstance ?? allowAllGuard(),
            downloadsDirectory: downloadsDir,
            cacheDirectory: cacheDir
        )
        await container.bootstrap()
        return container
    }

    private func torrentStream(
        id: String,
        quality: String?,
        title: String? = nil,
        seeders: Int? = 25,
        infoHash: String
    ) -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: title ?? "\(quality ?? "SD") Torrent",
            source: .torrent(
                magnetURI: "magnet:?xt=urn:btih:\(infoHash)",
                infoHash: infoHash,
                fileIndex: nil,
                fileName: nil
            ),
            providerKind: .addon,
            providerID: "addon.test",
            quality: quality,
            seeders: seeders,
            sizeBytes: 4_000_000_000
        )
    }

    private func directStream(id: String, quality: String? = "1080p") -> Vesper.Stream {
        Vesper.Stream(
            id: id,
            title: "\(quality ?? "Direct") Direct Stream",
            source: .direct(url: URL(string: "https://cdn.example.com/\(id).mp4")!),
            providerKind: .addon,
            providerID: "addon.test",
            quality: quality
        )
    }

    // MARK: - AppContainer bootstrap & keep-alive sync

    func testAppContainerBootstrapsAndSyncsBackgroundKeepAliveSetting() async throws {
        let storeDir = try makeDirectory("store-\(UUID().uuidString)")
        let downloadsDir = try makeDirectory("downloads")
        let cacheDir = try makeDirectory("cache")
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)

        let container = try await makeContainer(
            storeDirectory: storeDir,
            downloadsDirectory: downloadsDir,
            cacheDirectory: cacheDir,
            keepAlive: keepAlive
        )

        XCTAssertNil(container.bootstrapError)
        XCTAssertTrue(container.profileManager.isBootstrapped)
        XCTAssertEqual(container.profileManager.profiles.count, 1)
        XCTAssertEqual(container.profileManager.activeProfile?.name, "Main")
        XCTAssertTrue(container.profileManager.settings.backgroundDownloadKeepAlive)
        XCTAssertTrue(container.backgroundKeepAlive.isEnabled)
        XCTAssertTrue(container.backgroundKeepAlive === keepAlive)
        XCTAssertEqual(container.downloadManager.downloadsDirectory, downloadsDir)
        XCTAssertEqual(container.streamCacheManager.cacheDirectory, cacheDir)

        // Turning off via AppContainer applies to both persisted Settings and keep-alive.
        try await container.updateSettings { $0.backgroundDownloadKeepAlive = false }
        XCTAssertFalse(container.profileManager.settings.backgroundDownloadKeepAlive)
        XCTAssertFalse(keepAlive.isEnabled)
        keepAlive.hasActiveDownloads = true
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertTrue(driver.isRunning == false)
        keepAlive.hasActiveDownloads = false

        // Enabling via an update through ProfileManager is observed and synced.
        var updated = container.profileManager.settings
        updated.backgroundDownloadKeepAlive = true
        try await container.profileManager.updateSettings(updated)
        let synced = await waitUntil { keepAlive.isEnabled }
        XCTAssertTrue(synced, "AppContainer should sync BackgroundDownloadKeepAlive from AppSettings changes")
        XCTAssertTrue(keepAlive.isEnabled)

        // A fresh container loading persisted settings syncs keep-alive on bootstrap.
        var persisted = container.profileManager.settings
        persisted.backgroundDownloadKeepAlive = false
        try await container.updateSettings(persisted)

        let freshKeepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let freshContainer = try await makeContainer(
            storeDirectory: storeDir,
            downloadsDirectory: try makeDirectory("downloads-2"),
            cacheDirectory: try makeDirectory("cache-2"),
            keepAlive: freshKeepAlive
        )
        XCTAssertFalse(freshContainer.profileManager.settings.backgroundDownloadKeepAlive)
        XCTAssertFalse(freshKeepAlive.isEnabled)
    }

    // MARK: - Stream Picker filters

    func testStreamPickerFilterMatchesQualityProtocolAndDownloaded() {
        let fourK = torrentStream(
            id: "4k",
            quality: "2160p",
            title: "Movie 2160p Dolby Vision",
            seeders: 80,
            infoHash: String(repeating: "a", count: 40)
        )
        let direct1080 = directStream(id: "direct1080", quality: "1080p")
        let torrent720 = torrentStream(
            id: "720",
            quality: "720p",
            title: "Movie 720p Web",
            seeders: 5,
            infoHash: String(repeating: "b", count: 40)
        )
        let localFile = temporaryDirectoryForFilter().appendingPathComponent("Offline.Movie.mkv")
        let downloaded = Vesper.Stream(
            id: "download:tmdb:550:Offline Movie",
            title: "Offline Movie",
            source: .direct(url: localFile),
            providerKind: nil,
            providerID: "download:tmdb:550:Offline Movie",
            quality: nil,
            seeders: nil,
            sizeBytes: 2_000_000_000
        )

        let ranked: [RankedStream] = [
            RankedStream(stream: fourK, guardDecision: .allowed, isLocalDownload: false, score: 900_000),
            RankedStream(stream: direct1080, guardDecision: .allowed, isLocalDownload: false, score: 500_000),
            RankedStream(stream: torrent720, guardDecision: .allowed, isLocalDownload: false, score: 300_000),
            RankedStream(stream: downloaded, guardDecision: .allowed, isLocalDownload: true, score: 10_000_000)
        ]

        XCTAssertEqual(
            StreamPickerFilter.all.apply(to: ranked).map(\.stream.id),
            ["4k", "direct1080", "720", "download:tmdb:550:Offline Movie"]
        )
        XCTAssertEqual(StreamPickerFilter.fourK.apply(to: ranked).map(\.stream.id), ["4k"])
        XCTAssertEqual(StreamPickerFilter.hd1080.apply(to: ranked).map(\.stream.id), ["direct1080"])
        XCTAssertEqual(StreamPickerFilter.hd720.apply(to: ranked).map(\.stream.id), ["720"])
        XCTAssertEqual(StreamPickerFilter.p2p.apply(to: ranked).map(\.stream.id), ["4k", "720"])
        XCTAssertEqual(StreamPickerFilter.direct.apply(to: ranked).map(\.stream.id), ["direct1080"])
        XCTAssertEqual(
            StreamPickerFilter.downloaded.apply(to: ranked).map(\.stream.id),
            ["download:tmdb:550:Offline Movie"]
        )
        // `filter(_:)` mirrors `apply(to:)`.
        XCTAssertEqual(
            StreamPickerFilter.p2p.filter(ranked).map(\.stream.id),
            StreamPickerFilter.p2p.apply(to: ranked).map(\.stream.id)
        )

        // Unknown title/quality falls back to 4K/1080p/720p text detection.
        let unlabeled4K = Vesper.Stream(
            id: "unlabeled-4k",
            title: "Some Movie 4K Remux",
            source: .direct(url: URL(string: "https://cdn.example.com/remux.mkv")!),
            quality: nil
        )
        let unlabeledRanked = RankedStream(
            stream: unlabeled4K,
            guardDecision: .allowed,
            isLocalDownload: false,
            score: 1
        )
        XCTAssertTrue(StreamPickerFilter.fourK.matches(unlabeledRanked))
    }

    private func temporaryDirectoryForFilter() -> URL {
        FileManager.default.temporaryDirectory
    }

    // MARK: - Auto-Play vs Stream Picker policy

    func testAutoPlayPicksHighestAllowedStreamAndFallsBackWhenP2PBlocked() async throws {
        let fourK = torrentStream(
            id: "4k",
            quality: "2160p",
            title: "Movie 2160p HDR",
            seeders: 100,
            infoHash: String(repeating: "c", count: 40)
        )
        let direct = directStream(id: "direct1080", quality: "1080p")
        let torrent720 = torrentStream(
            id: "720",
            quality: "720p",
            title: "Movie 720p",
            seeders: 10,
            infoHash: String(repeating: "d", count: 40)
        )

        let strictSettings = AppSettings(vpnOnlyP2P: true, wifiOnlyP2P: true)
        let allowedGuard = allowAllGuard(isVPNActive: true)
        let allowedRanked = StreamRanker(networkGuard: allowedGuard).rank(
            candidates: [torrent720, direct, fourK],
            settings: strictSettings
        )

        // Stream Picker mode always opens the picker.
        XCTAssertEqual(
            StreamStartPolicy.decide(rankedStreams: allowedRanked, streamStartMode: .picker),
            .openPicker(message: nil)
        )

        // Auto-Play picks the highest-ranked allowed Stream.
        let autoOutcome = StreamStartPolicy.decide(
            rankedStreams: allowedRanked,
            streamStartMode: .autoPlay
        )
        switch autoOutcome {
        case .autoPlay(let stream, let available):
            XCTAssertEqual(stream.stream.id, "4k")
            XCTAssertEqual(available.count, allowedRanked.count)
            XCTAssertTrue(stream.isAllowed)
        case .openPicker(let message):
            XCTFail("Expected auto-play to pick a Stream, got picker message: \(message ?? "nil")")
        }

        // All P2P Streams blocked by VPN-only lock: auto-play falls back cleanly.
        let blockedGuard = allowAllGuard(isVPNActive: false)
        let ranker = StreamRanker(networkGuard: blockedGuard)
        let blockedRanked = ranker.rank(
            candidates: [fourK, torrent720],
            settings: strictSettings
        )
        XCTAssertTrue(blockedRanked.allSatisfy { !$0.isAllowed })
        switch StreamStartPolicy.decide(rankedStreams: blockedRanked, streamStartMode: .autoPlay) {
        case .autoPlay:
            XCTFail("All blocked P2P Streams must never auto-play")
        case .openPicker(let message):
            let text = try XCTUnwrap(message)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("blocked"))
            XCTAssertTrue(text.localizedCaseInsensitiveContains("P2P"))
        }

        // A mixed list skips blocked torrents and picks the allowed direct Stream.
        let mixedRanked = ranker.rank(
            candidates: [fourK, direct],
            settings: strictSettings
        )
        switch StreamStartPolicy.decide(rankedStreams: mixedRanked, streamStartMode: .autoPlay) {
        case .autoPlay(let stream, _):
            XCTAssertEqual(stream.stream.id, "direct1080")
            XCTAssertTrue(stream.isAllowed)
        case .openPicker(let message):
            XCTFail("Expected allowed direct Stream to auto-play, got: \(message ?? "nil")")
        }

        // AppContainer honors the active Profile's StreamStartMode.
        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let container = try await makeContainer(keepAlive: keepAlive)
        try await container.updatePlaybackPreferences { $0.streamStartMode = .autoPlay }
        switch container.playbackDecision(for: allowedRanked) {
        case .autoPlay(let stream, _):
            XCTAssertEqual(stream.stream.id, "4k")
        case .openPicker:
            XCTFail("AppContainer should resolve Instant Auto-Play for the active Profile")
        }

        try await container.updatePlaybackPreferences { $0.streamStartMode = .picker }
        XCTAssertEqual(
            container.playbackDecision(for: allowedRanked),
            .openPicker(message: nil)
        )
    }

    // MARK: - Per-Profile isolation vs device-wide Settings

    func testSettingsPersistAcrossProfileSwitchesWithIsolation() async throws {
        let storeDir = try makeDirectory("store-\(UUID().uuidString)")
        let downloadsDir = try makeDirectory("downloads")
        let cacheDir = try makeDirectory("cache")
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        let container = try await makeContainer(
            storeDirectory: storeDir,
            downloadsDirectory: downloadsDir,
            cacheDirectory: cacheDir,
            keepAlive: keepAlive
        )

        let mainID = try XCTUnwrap(container.profileManager.activeProfileID)

        // Configure Main Profile playback preferences.
        try await container.updatePlaybackPreferences { preferences in
            preferences.streamStartMode = .autoPlay
            preferences.autoPlayNextEpisode = false
            preferences.autoSkipIntro = false
            preferences.autoSkipRecap = false
            preferences.audioLanguage = "ja"
            preferences.subtitleLanguage = "fr"
        }

        // Configure device-wide settings.
        try await container.updateSettings { settings in
            settings.vpnOnlyP2P = true
            settings.wifiOnlyP2P = true
            settings.streamCacheLimitGB = 45
            settings.backgroundDownloadKeepAlive = false
        }
        XCTAssertFalse(keepAlive.isEnabled)

        // Create and switch to a second Profile.
        let kids = try await container.profileManager.createProfile(
            name: "Kids",
            avatarSymbol: "star.circle"
        )
        try await container.profileManager.switchProfile(to: kids.id)

        XCTAssertEqual(container.profileManager.activeProfile?.name, "Kids")
        let kidsPrefs = try XCTUnwrap(container.profileManager.activeProfile?.playbackPreferences)
        XCTAssertEqual(kidsPrefs.streamStartMode, .picker)
        XCTAssertTrue(kidsPrefs.autoPlayNextEpisode)
        XCTAssertTrue(kidsPrefs.autoSkipIntro)
        XCTAssertTrue(kidsPrefs.autoSkipRecap)
        XCTAssertNil(kidsPrefs.audioLanguage)
        XCTAssertNil(kidsPrefs.subtitleLanguage)

        // Device-wide settings remain shared across Profiles.
        XCTAssertTrue(container.profileManager.settings.vpnOnlyP2P)
        XCTAssertTrue(container.profileManager.settings.wifiOnlyP2P)
        XCTAssertEqual(container.profileManager.settings.streamCacheLimitGB, 45)
        XCTAssertFalse(container.profileManager.settings.backgroundDownloadKeepAlive)
        XCTAssertFalse(keepAlive.isEnabled)

        // Give Kids its own distinct preferences.
        try await container.updatePlaybackPreferences { preferences in
            preferences.streamStartMode = .picker
            preferences.autoSkipIntro = true
            preferences.subtitleLanguage = "en"
        }

        // Switching back restores Main's isolated preferences.
        try await container.profileManager.switchProfile(to: mainID)
        let mainPrefs = try XCTUnwrap(container.profileManager.activeProfile?.playbackPreferences)
        XCTAssertEqual(mainPrefs.streamStartMode, .autoPlay)
        XCTAssertFalse(mainPrefs.autoPlayNextEpisode)
        XCTAssertFalse(mainPrefs.autoSkipIntro)
        XCTAssertFalse(mainPrefs.autoSkipRecap)
        XCTAssertEqual(mainPrefs.audioLanguage, "ja")
        XCTAssertEqual(mainPrefs.subtitleLanguage, "fr")
        XCTAssertTrue(container.profileManager.settings.vpnOnlyP2P)
        XCTAssertEqual(container.profileManager.settings.streamCacheLimitGB, 45)

        // Fresh LocalStore + AppContainer verifies disk persistence and bootstrap sync.
        let freshKeepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: true)
        let freshContainer = try await makeContainer(
            storeDirectory: storeDir,
            downloadsDirectory: try makeDirectory("downloads-2"),
            cacheDirectory: try makeDirectory("cache-2"),
            keepAlive: freshKeepAlive
        )

        XCTAssertEqual(freshContainer.profileManager.profiles.count, 2)
        XCTAssertEqual(freshContainer.profileManager.activeProfileID, mainID)
        let reloadedMain = try XCTUnwrap(freshContainer.profileManager.activeProfile?.playbackPreferences)
        XCTAssertEqual(reloadedMain.streamStartMode, .autoPlay)
        XCTAssertFalse(reloadedMain.autoSkipIntro)
        XCTAssertEqual(reloadedMain.audioLanguage, "ja")
        let reloadedKids = try XCTUnwrap(
            freshContainer.profileManager.profiles.first(where: { $0.id == kids.id })?.playbackPreferences
        )
        XCTAssertEqual(reloadedKids.streamStartMode, .picker)
        XCTAssertTrue(reloadedKids.autoSkipIntro)
        XCTAssertEqual(reloadedKids.subtitleLanguage, "en")

        let reloadedSettings = freshContainer.profileManager.settings
        XCTAssertTrue(reloadedSettings.vpnOnlyP2P)
        XCTAssertTrue(reloadedSettings.wifiOnlyP2P)
        XCTAssertEqual(reloadedSettings.streamCacheLimitGB, 45)
        XCTAssertFalse(reloadedSettings.backgroundDownloadKeepAlive)
        XCTAssertFalse(freshKeepAlive.isEnabled)
    }
}
