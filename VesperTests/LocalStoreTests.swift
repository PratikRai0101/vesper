import XCTest
@testable import Vesper

final class LocalStoreTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try super.tearDownWithError()
    }

    private func makeTemporaryDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperLocalStore-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return directory
    }

    private func makeProfile(name: String, id: UUID = UUID()) -> Profile {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        return Profile(id: id, name: name, createdAt: date, updatedAt: date)
    }

    func testAtomicSaveLoadAndPerProfileFileLayout() async throws {
        let directory = try makeTemporaryDirectory("layout")
        let store = LocalStore(baseDirectory: directory)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let profile = makeProfile(name: "Main")
        let profilesState = ProfilesState(profiles: [profile], activeProfileID: profile.id)
        try await store.saveProfilesState(profilesState)

        var shared = SharedState()
        shared.settings.tmdbAPIKey = "secret-key"
        shared.settings.streamCacheLimitGB = 15
        try await store.saveSharedState(shared)

        let progress = WatchProgress(
            profileID: profile.id,
            target: .title(titleID: "tmdb:550"),
            positionSeconds: 1200,
            durationSeconds: 4800,
            isCompleted: false,
            updatedAt: date
        )
        let title = Title(tmdbID: 550, name: "Fight Club")
        let libraryItem = LibraryItem(profileID: profile.id, title: title, addedAt: date)
        let profileState = ProfileState(watchProgress: [progress], library: [libraryItem])
        try await store.saveProfileState(profileState, id: profile.id)

        // Files live locally under the supplied Application Support directory.
        let profilesFile = directory.appendingPathComponent("profiles.json")
        let sharedFile = directory.appendingPathComponent("shared.json")
        let profileStateFile = directory
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("state.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: profilesFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: profileStateFile.path))

        let loadedProfiles = try await store.loadProfilesState()
        let loadedShared = try await store.loadSharedState()
        let loadedState = try await store.loadProfileState(id: profile.id)
        XCTAssertEqual(loadedProfiles, profilesState)
        XCTAssertEqual(loadedShared, shared)
        XCTAssertEqual(loadedState, profileState)

        // Atomic overwrite replaces previous contents in place.
        var updatedState = loadedState
        updatedState.watchProgress[0].positionSeconds = 2400
        try await store.saveProfileState(updatedState, id: profile.id)
        let reloaded = try await store.loadProfileState(id: profile.id)
        XCTAssertEqual(reloaded.watchProgress[0].positionSeconds, 2400)
        XCTAssertEqual(reloaded.library.count, 1)

        // Deleting isolated Profile state removes only that Profile's directory.
        try await store.deleteProfileState(id: profile.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: profileStateFile.path))
        let emptyState = try await store.loadProfileState(id: profile.id)
        XCTAssertEqual(emptyState, ProfileState())
        XCTAssertTrue(FileManager.default.fileExists(atPath: profilesFile.path))
    }

    func testBackupExportImportRoundTripAndStaleProfileCleanup() async throws {
        let sourceDirectory = try makeTemporaryDirectory("backup-source")
        let destinationDirectory = try makeTemporaryDirectory("backup-destination")
        let source = LocalStore(baseDirectory: sourceDirectory)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let first = makeProfile(name: "Main")
        let second = makeProfile(name: "Kids")
        let profilesState = ProfilesState(profiles: [first, second], activeProfileID: second.id)
        try await source.saveProfilesState(profilesState)

        var shared = SharedState()
        shared.settings = AppSettings(
            tmdbAPIKey: "tmdb-key",
            streamCacheLimitGB: 20,
            vpnOnlyP2P: true,
            wifiOnlyP2P: true,
            backgroundDownloadKeepAlive: true
        )
        shared.addons = [
            Addon(
                id: "addon-1",
                name: "Addon",
                manifestURL: URL(string: "https://example.com/manifest.json")!,
                installedAt: date
            )
        ]
        shared.pluginRepositories = [
            PluginRepository(name: "Repo", manifestURL: URL(string: "https://example.com/repo.json")!, addedAt: date)
        ]
        shared.plugins = [
            Plugin(
                id: "plugin-1",
                name: "Plugin",
                scriptURL: URL(string: "https://example.com/plugin.js")!,
                installedAt: date
            )
        ]
        shared.downloads = [
            DownloadItem(
                id: "download-1",
                titleID: "tmdb:550",
                displayName: "Fight Club",
                outputPath: "/tmp/fight-club.mkv",
                totalBytes: 100,
                downloadedBytes: 100,
                state: .completed,
                createdAt: date
            )
        ]
        shared.streamCache = [
            StreamCacheEntry(
                titleID: "tmdb:550",
                infoHash: String(repeating: "ab", count: 20),
                fileIndex: 0,
                fileName: "fight-club.mkv",
                sizeBytes: 100,
                directoryPath: "/tmp/cache",
                createdAt: date,
                lastAccessedAt: date
            )
        ]
        try await source.saveSharedState(shared)

        let firstState = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: first.id,
                    target: .title(titleID: "tmdb:550"),
                    positionSeconds: 500,
                    durationSeconds: 1000,
                    updatedAt: date
                )
            ],
            library: [LibraryItem(profileID: first.id, title: Title(tmdbID: 550, name: "Fight Club"), addedAt: date)]
        )
        let secondState = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: second.id,
                    target: .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 1),
                    positionSeconds: 100,
                    durationSeconds: 3000,
                    updatedAt: date
                )
            ],
            library: []
        )
        try await source.saveProfileState(firstState, id: first.id)
        try await source.saveProfileState(secondState, id: second.id)

        let backupData = try await source.exportBackup()
        let backup = try JSONDecoder.vesper.decode(VesperBackup.self, from: backupData)
        XCTAssertEqual(backup.schemaVersion, VesperBackup.currentSchemaVersion)
        XCTAssertEqual(backup.profiles, profilesState)
        XCTAssertEqual(backup.shared, shared)
        XCTAssertEqual(backup.profileStates[first.id.uuidString.lowercased()], firstState)
        XCTAssertEqual(backup.profileStates[second.id.uuidString.lowercased()], secondState)

        // Destination already has a stale Profile that must be cleaned up.
        let destination = LocalStore(baseDirectory: destinationDirectory)
        let stale = makeProfile(name: "Stale")
        try await destination.saveProfilesState(ProfilesState(profiles: [stale], activeProfileID: stale.id))
        try await destination.saveProfileState(ProfileState(), id: stale.id)
        let staleDirectory = destinationDirectory
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(stale.id.uuidString.lowercased(), isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleDirectory.path))

        try await destination.importBackup(backupData)

        let restoredProfiles = try await destination.loadProfilesState()
        let restoredShared = try await destination.loadSharedState()
        XCTAssertEqual(restoredProfiles, profilesState)
        XCTAssertEqual(restoredShared, shared)
        let restoredFirst = try await destination.loadProfileState(id: first.id)
        let restoredSecond = try await destination.loadProfileState(id: second.id)
        XCTAssertEqual(restoredFirst, firstState)
        XCTAssertEqual(restoredSecond, secondState)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleDirectory.path))
    }

    func testImportRejectsInvalidDataAndUnsupportedVersions() async throws {
        let directory = try makeTemporaryDirectory("backup-invalid")
        let store = LocalStore(baseDirectory: directory)

        do {
            try await store.importBackup(Data("not json".utf8))
            XCTFail("Expected decoding failure")
        } catch {
            // Expected.
        }

        let futureBackup = VesperBackup(
            schemaVersion: 999,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            profiles: ProfilesState(),
            shared: SharedState(),
            profileStates: [:]
        )
        do {
            try await store.importBackup(futureBackup)
            XCTFail("Expected unsupported version failure")
        } catch let error as LocalStoreError {
            XCTAssertEqual(error, .unsupportedBackupVersion(999))
        }
    }
}

private extension JSONDecoder {
    static var vesper: JSONDecoder {
        LocalStore.makeDecoder()
    }
}
