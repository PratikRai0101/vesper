import XCTest
@testable import Vesper

final class DomainModelTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func assertCodableRoundTrip<T: Codable & Equatable>(
        _ value: T,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(T.self, from: data)
        XCTAssertEqual(decoded, value, file: file, line: line)
    }

    func testTitleAndEpisodeRoundTrip() throws {
        let title = Title(
            tmdbID: 1396,
            externalIDs: ExternalIDs(imdbID: "tt0903747", malID: 5114),
            name: "Breaking Bad",
            kind: .series,
            overview: "A chemistry teacher turns to crime.",
            posterPath: "/poster.jpg",
            backdropPath: "/backdrop.jpg",
            releaseDate: "2008-01-20",
            genres: ["Drama", "Crime"],
            runtimeMinutes: 47,
            rating: 8.9,
            numberOfSeasons: 5
        )
        XCTAssertEqual(title.id, "tmdb:1396")
        XCTAssertEqual(title.imdbID, "tt0903747")
        XCTAssertEqual(title.malID, 5114)
        try assertCodableRoundTrip(title)

        let episode = Episode(
            titleID: title.id,
            seasonNumber: 1,
            episodeNumber: 1,
            name: "Pilot",
            overview: "The beginning.",
            stillPath: "/still.jpg",
            airDate: "2008-01-20",
            runtimeMinutes: 58,
            rating: 8.7
        )
        XCTAssertEqual(episode.id, "tmdb:1396:s1e1")
        try assertCodableRoundTrip(episode)
    }

    func testAddonAndPluginRoundTrip() throws {
        let repositoryURL = URL(string: "https://plugins.example.com/manifest.json")!
        let addon = Addon(
            id: "com.example.stremio",
            name: "Example Addon",
            manifestURL: URL(string: "https://addons.example.com/manifest.json")!,
            version: "1.2.3",
            description: "Streams and catalogs.",
            resources: ["catalog", "meta", "stream"],
            types: ["movie", "series"],
            catalogs: [AddonCatalog(id: "top", type: "movie", name: "Top Movies")],
            isEnabled: true,
            installedAt: fixedDate,
            updatedAt: fixedDate.addingTimeInterval(60)
        )
        try assertCodableRoundTrip(addon)

        let repository = PluginRepository(
            name: "Nuvio Community",
            manifestURL: repositoryURL,
            isEnabled: true,
            addedAt: fixedDate,
            lastRefreshedAt: fixedDate.addingTimeInterval(120)
        )
        XCTAssertEqual(repository.id, repositoryURL.absoluteString)
        try assertCodableRoundTrip(repository)

        let plugin = Plugin(
            id: "com.example.plugin",
            repositoryID: repository.id,
            name: "Example Plugin",
            version: "2.0.0",
            author: "Vesper",
            description: "Discovers streams.",
            scriptURL: URL(string: "https://plugins.example.com/example.js")!,
            iconURL: URL(string: "https://plugins.example.com/icon.png")!,
            isEnabled: true,
            installedAt: fixedDate,
            updatedAt: fixedDate.addingTimeInterval(30)
        )
        try assertCodableRoundTrip(plugin)
    }

    func testStreamRoundTripForDirectAndTorrentSources() throws {
        let direct = Stream(
            id: "addon:direct:1",
            title: "1080p WebRip",
            source: .direct(url: URL(string: "https://cdn.example.com/movie.mkv")!),
            providerKind: .addon,
            providerID: "com.example.stremio",
            quality: "1080p",
            sizeBytes: 4_000_000_000,
            headers: ["Authorization": "Bearer token"],
            subtitles: [StreamSubtitle(url: URL(string: "https://cdn.example.com/en.vtt")!, language: "en", label: "English")]
        )
        XCTAssertFalse(direct.isTorrent)
        try assertCodableRoundTrip(direct)

        let torrent = Stream(
            id: "plugin:torrent:2",
            title: "2160p HDR",
            source: .torrent(
                magnetURI: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
                infoHash: "0123456789abcdef0123456789abcdef01234567",
                fileIndex: 0,
                fileName: "movie.mkv"
            ),
            providerKind: .plugin,
            providerID: "com.example.plugin",
            quality: "2160p",
            seeders: 128,
            sizeBytes: 12_000_000_000
        )
        XCTAssertTrue(torrent.isTorrent)
        try assertCodableRoundTrip(torrent)
    }

    func testSkipSegmentRoundTripAndComputedValues() throws {
        let segment = SkipSegment(
            kind: .intro,
            startTime: 12.5,
            endTime: 72.25,
            source: "IntroDB",
            targetID: "tmdb:1396:s1e1",
            confidence: 0.95
        )
        XCTAssertEqual(segment.duration, 59.75, accuracy: 0.0001)
        XCTAssertTrue(segment.isValid)
        XCTAssertTrue(segment.id.contains("intro"))
        try assertCodableRoundTrip(segment)

        let invalid = SkipSegment(kind: .outro, startTime: 100, endTime: 50)
        XCTAssertFalse(invalid.isValid)
    }

    func testProfilePlaybackPreferencesAndTrackerCredentialsRoundTrip() throws {
        let trakt = TrackerCredentials(
            accessToken: "access",
            refreshToken: "refresh",
            expiresAt: fixedDate.addingTimeInterval(3600),
            username: "viewer"
        )
        let simkl = TrackerCredentials(accessToken: "simkl-access", username: "viewer2")
        let preferences = PlaybackPreferences(
            streamStartMode: .autoPlay,
            autoPlayNextEpisode: false,
            autoSkipIntro: true,
            autoSkipRecap: false,
            autoSkipOutro: true,
            subtitleLanguage: "en",
            audioLanguage: "ja",
            playbackSpeed: 1.25
        )
        XCTAssertEqual(StreamStartMode.picker.rawValue, "picker")
        XCTAssertEqual(StreamStartMode.autoPlay.rawValue, "autoPlay")

        let profile = Profile(
            name: "Living Room",
            avatarSymbol: "tv",
            createdAt: fixedDate,
            updatedAt: fixedDate.addingTimeInterval(90),
            playbackPreferences: preferences,
            traktCredentials: trakt,
            simklCredentials: simkl,
            lastSyncedAt: fixedDate.addingTimeInterval(300)
        )
        try assertCodableRoundTrip(profile)
        try assertCodableRoundTrip(preferences)
        try assertCodableRoundTrip(trakt)
    }

    func testWatchProgressAndLibraryItemRoundTrip() throws {
        let profileID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let title = Title(tmdbID: 550, name: "Fight Club", kind: .movie, runtimeMinutes: 139)

        let movieProgress = WatchProgress(
            profileID: profileID,
            target: .title(titleID: title.id),
            positionSeconds: 4000,
            durationSeconds: 8000,
            isCompleted: false,
            updatedAt: fixedDate
        )
        XCTAssertEqual(movieProgress.progressFraction, 0.5, accuracy: 0.0001)
        try assertCodableRoundTrip(movieProgress)

        let episodeProgress = WatchProgress(
            profileID: profileID,
            target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 2),
            positionSeconds: 1800,
            durationSeconds: 2820,
            isCompleted: false,
            updatedAt: fixedDate
        )
        try assertCodableRoundTrip(episodeProgress)
        XCTAssertEqual(episodeProgress.target.id, "episode:tmdb:1396:s1e2")

        let completed = WatchProgress(
            profileID: profileID,
            target: .title(titleID: title.id),
            positionSeconds: 8000,
            durationSeconds: 8000,
            updatedAt: fixedDate
        )
        XCTAssertTrue(completed.isCompleted)

        let item = LibraryItem(
            profileID: profileID,
            title: title,
            addedAt: fixedDate,
            lastOpenedAt: fixedDate.addingTimeInterval(10),
            note: "Watch with friends"
        )
        XCTAssertEqual(item.id, "11111111-2222-3333-4444-555555555555:tmdb:550")
        try assertCodableRoundTrip(item)
    }

    func testStorageModelsRoundTrip() throws {
        let cache = StreamCacheEntry(
            titleID: "tmdb:550",
            infoHash: String(repeating: "ab", count: 20),
            fileIndex: 1,
            fileName: "fight-club.mkv",
            sizeBytes: 5_000_000_000,
            directoryPath: "/tmp/vesper/cache/abc",
            createdAt: fixedDate,
            lastAccessedAt: fixedDate.addingTimeInterval(120)
        )
        XCTAssertEqual(cache.id, "\(String(repeating: "ab", count: 20)):1")
        try assertCodableRoundTrip(cache)

        let download = DownloadItem(
            id: "download-1",
            titleID: "tmdb:1396",
            episodeID: "tmdb:1396:s1e1",
            displayName: "Breaking Bad S01E01",
            infoHash: String(repeating: "cd", count: 20),
            magnetURI: "magnet:?xt=urn:btih:\(String(repeating: "cd", count: 20))",
            fileIndex: 0,
            outputPath: "/var/mobile/Vesper/Downloads/BB-S01E01.mkv",
            totalBytes: 2_000_000_000,
            downloadedBytes: 1_000_000_000,
            state: .downloading,
            createdAt: fixedDate,
            completedAt: nil,
            errorMessage: nil
        )
        XCTAssertEqual(download.progressFraction, 0.5, accuracy: 0.0001)
        try assertCodableRoundTrip(download)

        for state in DownloadState.allCases {
            var copy = download
            copy.state = state
            try assertCodableRoundTrip(copy)
        }
    }

    func testAppSettingsDefaultsAndRoundTrip() throws {
        let defaults = AppSettings()
        XCTAssertEqual(defaults.tmdbAPIKey, "")
        XCTAssertEqual(defaults.streamCacheLimitGB, 30)
        XCTAssertFalse(defaults.vpnOnlyP2P)
        XCTAssertFalse(defaults.wifiOnlyP2P)
        XCTAssertTrue(defaults.backgroundDownloadKeepAlive)
        XCTAssertEqual(defaults.streamCacheLimitBytes, 30 * 1_073_741_824)
        try assertCodableRoundTrip(defaults)

        let custom = AppSettings(
            tmdbAPIKey: "tmdb-key",
            streamCacheLimitGB: 12,
            vpnOnlyP2P: true,
            wifiOnlyP2P: true,
            backgroundDownloadKeepAlive: false
        )
        try assertCodableRoundTrip(custom)

        let data = try JSONEncoder().encode(custom)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["tmdbAPIKey"] as? String, "tmdb-key")
        XCTAssertEqual(json["streamCacheLimitGB"] as? Int, 12)
        XCTAssertEqual(json["vpnOnlyP2P"] as? Bool, true)
        XCTAssertEqual(json["wifiOnlyP2P"] as? Bool, true)
        XCTAssertEqual(json["backgroundDownloadKeepAlive"] as? Bool, false)
    }
}
