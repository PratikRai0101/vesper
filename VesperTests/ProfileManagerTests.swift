import XCTest
@testable import Vesper

@MainActor
final class ProfileManagerTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() async throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    private func makeStore(_ label: String) throws -> (LocalStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperProfileManager-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return (LocalStore(baseDirectory: directory), directory)
    }

    func testBootstrapCreatesDefaultProfileOnFirstLaunch() async throws {
        let (store, _) = try makeStore("default-profile")
        let manager = ProfileManager(store: store)

        try await manager.bootstrap()

        XCTAssertTrue(manager.isBootstrapped)
        XCTAssertEqual(manager.profiles.count, 1)
        let profile = try XCTUnwrap(manager.activeProfile)
        XCTAssertEqual(profile.name, "Main")
        XCTAssertEqual(manager.activeProfileID, profile.id)
        XCTAssertTrue(manager.watchProgress.isEmpty)
        XCTAssertTrue(manager.library.isEmpty)
        XCTAssertEqual(manager.settings, AppSettings())

        // A second manager over the same store must not create another default.
        let second = ProfileManager(store: store)
        try await second.bootstrap()
        XCTAssertEqual(second.profiles.count, 1)
        XCTAssertEqual(second.activeProfileID, profile.id)
    }

    func testProfileIsolationForWatchProgressAndLibrary() async throws {
        let (store, _) = try makeStore("isolation")
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()

        let main = try XCTUnwrap(manager.activeProfile)
        let kids = try await manager.createProfile(name: "Kids", avatarSymbol: "star")
        XCTAssertEqual(manager.profiles.count, 2)
        // Creating a Profile does not change the active Profile.
        XCTAssertEqual(manager.activeProfileID, main.id)

        // Main gets a movie in its Library and Watch Progress.
        let movie = Title(tmdbID: 550, name: "Fight Club", kind: .movie)
        try await manager.addToLibrary(movie)
        let mainProgress = try await manager.recordWatchProgress(
            target: .title(titleID: movie.id),
            positionSeconds: 1200,
            durationSeconds: 4800,
            isCompleted: false
        )
        XCTAssertEqual(mainProgress.profileID, main.id)
        XCTAssertEqual(manager.library.map(\.title.id), ["tmdb:550"])
        XCTAssertEqual(manager.watchProgress.count, 1)

        // Switch to Kids: its Watch Progress and Library must be empty.
        try await manager.switchProfile(to: kids.id)
        XCTAssertEqual(manager.activeProfileID, kids.id)
        XCTAssertTrue(manager.watchProgress.isEmpty)
        XCTAssertTrue(manager.library.isEmpty)

        // Kids records its own episode progress and saves its own Title.
        let series = Title(tmdbID: 1396, name: "Breaking Bad", kind: .series)
        try await manager.addToLibrary(series)
        let kidsProgress = try await manager.recordWatchProgress(
            target: .episode(titleID: series.id, seasonNumber: 1, episodeNumber: 1),
            positionSeconds: 60,
            durationSeconds: 3600,
            isCompleted: false
        )
        XCTAssertEqual(kidsProgress.profileID, kids.id)
        XCTAssertEqual(manager.library.map(\.title.id), ["tmdb:1396"])
        XCTAssertEqual(manager.watchProgress.map(\.profileID), [kids.id])

        // Main's data is untouched and still stored separately.
        XCTAssertEqual(manager.library(for: main.id).map(\.title.id), ["tmdb:550"])
        XCTAssertEqual(manager.watchProgress(for: main.id).count, 1)
        XCTAssertEqual(manager.watchProgress(for: main.id).first?.profileID, main.id)
        XCTAssertEqual(manager.watchProgress(for: kids.id).first?.profileID, kids.id)

        // Switch back and verify isolation survives.
        try await manager.switchProfile(to: main.id)
        XCTAssertEqual(manager.library.map(\.title.id), ["tmdb:550"])
        XCTAssertEqual(manager.watchProgress.count, 1)
        XCTAssertEqual(manager.watchProgress.first?.target, .title(titleID: "tmdb:550"))
    }

    func testSharedDeviceWideStateIsVisibleAcrossProfilesAndPersists() async throws {
        let (store, _) = try makeStore("shared")
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()

        let main = try XCTUnwrap(manager.activeProfile)
        let second = try await manager.createProfile(name: "Bedroom")

        let addon = Addon(
            id: "addon-1",
            name: "Streams",
            manifestURL: URL(string: "https://example.com/manifest.json")!
        )
        let repository = PluginRepository(
            name: "Repo",
            manifestURL: URL(string: "https://example.com/repo.json")!
        )
        let plugin = Plugin(
            id: "plugin-1",
            name: "Scraper",
            scriptURL: URL(string: "https://example.com/plugin.js")!
        )
        let download = DownloadItem(
            id: "download-1",
            titleID: "tmdb:550",
            displayName: "Fight Club",
            outputPath: "/tmp/fight-club.mkv",
            totalBytes: 1000,
            downloadedBytes: 500,
            state: .downloading
        )
        let cacheEntry = StreamCacheEntry(
            titleID: "tmdb:550",
            infoHash: String(repeating: "ab", count: 20),
            fileIndex: 0,
            fileName: "fight-club.mkv",
            sizeBytes: 1000,
            directoryPath: "/tmp/cache"
        )
        let settings = AppSettings(
            tmdbAPIKey: "tmdb-key",
            streamCacheLimitGB: 40,
            vpnOnlyP2P: true,
            wifiOnlyP2P: true,
            backgroundDownloadKeepAlive: false
        )

        try await manager.upsertAddon(addon)
        try await manager.upsertPluginRepository(repository)
        try await manager.upsertPlugin(plugin)
        try await manager.upsertDownload(download)
        try await manager.upsertStreamCacheEntry(cacheEntry)
        try await manager.updateSettings(settings)

        // Shared state is visible from another Profile.
        try await manager.switchProfile(to: second.id)
        XCTAssertEqual(manager.addons, [addon])
        XCTAssertEqual(manager.pluginRepositories, [repository])
        XCTAssertEqual(manager.plugins, [plugin])
        XCTAssertEqual(manager.downloads, [download])
        XCTAssertEqual(manager.streamCache, [cacheEntry])
        XCTAssertEqual(manager.settings, settings)

        // No per-Profile copy of shared state exists.
        XCTAssertTrue(manager.library.isEmpty)
        XCTAssertTrue(manager.watchProgress.isEmpty)

        // Mutating shared state from the second Profile is visible from the first.
        var updatedDownload = download
        updatedDownload.downloadedBytes = 1000
        updatedDownload.state = .completed
        try await manager.upsertDownload(updatedDownload)

        try await manager.switchProfile(to: main.id)
        XCTAssertEqual(manager.downloads.first?.state, .completed)

        // Fresh manager instance reloads all state from the local store.
        let reloaded = ProfileManager(store: store)
        try await reloaded.bootstrap()
        XCTAssertEqual(reloaded.profiles.map(\.id), [main.id, second.id])
        XCTAssertEqual(reloaded.activeProfileID, main.id)
        XCTAssertEqual(reloaded.addons, [addon])
        XCTAssertEqual(reloaded.plugins, [plugin])
        XCTAssertEqual(reloaded.pluginRepositories, [repository])
        XCTAssertEqual(reloaded.downloads, [updatedDownload])
        XCTAssertEqual(reloaded.streamCache, [cacheEntry])
        XCTAssertEqual(reloaded.settings, settings)
    }

    func testUpdateSwitchDeleteProfileLifecycle() async throws {
        let (store, _) = try makeStore("lifecycle")
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()

        let main = try XCTUnwrap(manager.activeProfile)
        let second = try await manager.createProfile(name: "Second")
        try await manager.switchProfile(to: second.id)

        var updated = second
        updated.name = "Den"
        updated.playbackPreferences.streamStartMode = .autoPlay
        updated.traktCredentials = TrackerCredentials(accessToken: "token", username: "den")
        try await manager.updateProfile(updated)

        let updatedProfile = try XCTUnwrap(manager.profiles.first { $0.id == second.id })
        XCTAssertEqual(updatedProfile.name, "Den")
        XCTAssertEqual(updatedProfile.playbackPreferences.streamStartMode, .autoPlay)
        XCTAssertEqual(updatedProfile.traktCredentials?.username, "den")

        // Deleting the active Profile switches to the remaining one and removes
        // its isolated state directory.
        try await manager.recordWatchProgress(
            target: .title(titleID: "tmdb:550"),
            positionSeconds: 10,
            durationSeconds: 100
        )
        let secondStateDirectory = store.baseDirectory
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(second.id.uuidString.lowercased(), isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondStateDirectory.path))

        try await manager.deleteProfile(id: second.id)
        XCTAssertEqual(manager.profiles.map(\.id), [main.id])
        XCTAssertEqual(manager.activeProfileID, main.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondStateDirectory.path))

        do {
            try await manager.deleteProfile(id: main.id)
            XCTFail("Deleting the final Profile must fail")
        } catch let error as ProfileManagerError {
            XCTAssertEqual(error, .cannotDeleteLastProfile)
        }

        do {
            try await manager.switchProfile(to: second.id)
            XCTFail("Switching to a deleted Profile must fail")
        } catch let error as ProfileManagerError {
            XCTAssertEqual(error, .profileNotFound)
        }
    }

    func testBackupExportAndImportRestoresProfilesAndSharedState() async throws {
        let (sourceStore, _) = try makeStore("backup-source")
        let (destinationStore, _) = try makeStore("backup-destination")
        let source = ProfileManager(store: sourceStore)
        try await source.bootstrap()

        let main = try XCTUnwrap(source.activeProfile)
        let second = try await source.createProfile(name: "Travel")
        try await source.addToLibrary(Title(tmdbID: 550, name: "Fight Club"))
        try await source.recordWatchProgress(
            target: .title(titleID: "tmdb:550"),
            positionSeconds: 100,
            durationSeconds: 1000
        )
        try await source.updateSettings(AppSettings(tmdbAPIKey: "key", streamCacheLimitGB: 12))
        try await source.upsertAddon(
            Addon(id: "addon", name: "Addon", manifestURL: URL(string: "https://example.com/a.json")!)
        )

        let data = try await source.exportBackup()

        let destination = ProfileManager(store: destinationStore)
        try await destination.importBackup(data)

        XCTAssertEqual(destination.profiles.map(\.id), [main.id, second.id])
        XCTAssertEqual(destination.activeProfileID, main.id)
        XCTAssertEqual(destination.library.map(\.title.id), ["tmdb:550"])
        XCTAssertEqual(destination.watchProgress.first?.positionSeconds, 100)
        XCTAssertEqual(destination.settings.tmdbAPIKey, "key")
        XCTAssertEqual(destination.settings.streamCacheLimitGB, 12)
        XCTAssertEqual(destination.addons.map(\.id), ["addon"])
        XCTAssertTrue(destination.library(for: second.id).isEmpty)
        XCTAssertTrue(destination.watchProgress(for: second.id).isEmpty)
    }
}
