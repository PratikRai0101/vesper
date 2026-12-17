import XCTest
@testable import Vesper

@MainActor
final class RecommendationPersistenceTests: XCTestCase {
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
            .appendingPathComponent("VesperRecommendations-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return (LocalStore(baseDirectory: directory), directory)
    }

    private let oldStateFixture = """
    {
      "watchProgress": [
        {
          "profileID": "44444444-4444-4444-4444-444444444444",
          "target": {
            "episode": {
              "titleID": "tmdb:1396",
              "seasonNumber": 1,
              "episodeNumber": 2
            }
          },
          "positionSeconds": 1200,
          "durationSeconds": 3600,
          "isCompleted": false,
          "updatedAt": "700000000"
        },
        {
          "profileID": "44444444-4444-4444-4444-444444444444",
          "target": { "title": { "titleID": "tmdb:550" } },
          "positionSeconds": 100,
          "durationSeconds": 100,
          "isCompleted": true,
          "updatedAt": "700000100"
        }
      ],
      "library": [
        {
          "profileID": "44444444-4444-4444-4444-444444444444",
          "title": {
            "tmdbID": 550,
            "externalIDs": { "imdbID": "tt0137523" },
            "name": "Fight Club",
            "kind": "movie",
            "overview": "An insomniac office worker.",
            "genres": ["Drama"],
            "rating": 8.4,
            "releaseDate": "1999-10-15"
          },
          "addedAt": "700000200"
        }
      ]
    }
    """

    private let oldBackupFixture = """
    {
      "schemaVersion": 1,
      "exportedAt": "700000500",
      "profiles": {
        "profiles": [
          {
            "id": "44444444-4444-4444-4444-444444444444",
            "name": "Main",
            "avatarSymbol": "person.crop.circle",
            "createdAt": "700000000",
            "updatedAt": "700000000",
            "playbackPreferences": {
              "streamStartMode": "picker",
              "autoPlayNextEpisode": true,
              "autoSkipIntro": true,
              "autoSkipRecap": true,
              "autoSkipOutro": false,
              "playbackSpeed": 1
            }
          }
        ],
        "activeProfileID": "44444444-4444-4444-4444-444444444444"
      },
      "shared": {
        "settings": {
          "tmdbAPIKey": "",
          "tmdbBaseURL": "https://api.themoviedb.org/3",
          "streamCacheLimitGB": 30,
          "vpnOnlyP2P": false,
          "wifiOnlyP2P": false,
          "backgroundDownloadKeepAlive": true
        },
        "addons": [],
        "plugins": [],
        "pluginRepositories": [],
        "downloads": [],
        "streamCache": []
      },
      "profileStates": {
        "44444444-4444-4444-4444-444444444444": {
          "watchProgress": [
            {
              "profileID": "44444444-4444-4444-4444-444444444444",
              "target": { "title": { "titleID": "tmdb:550" } },
              "positionSeconds": 80,
              "durationSeconds": 100,
              "isCompleted": false,
              "updatedAt": "700000100"
            }
          ],
          "library": [
            {
              "profileID": "44444444-4444-4444-4444-444444444444",
              "title": {
                "tmdbID": 550,
                "externalIDs": { "imdbID": "tt0137523" },
                "name": "Fight Club",
                "kind": "movie",
                "overview": "",
                "genres": []
              },
              "addedAt": "700000200"
            }
          ]
        }
      }
    }
    """

    func testOldFormatProfileStateDecodesWithoutLosingData() throws {
        let decoder = LocalStore.makeDecoder()
        let state = try decoder.decode(ProfileState.self, from: Data(oldStateFixture.utf8))

        XCTAssertEqual(state.watchProgress.count, 2)
        XCTAssertEqual(state.watchProgress[0].target, .episode(titleID: "tmdb:1396", seasonNumber: 1, episodeNumber: 2))
        XCTAssertEqual(state.watchProgress[0].positionSeconds, 1200)
        XCTAssertEqual(state.watchProgress[1].isCompleted, true)
        XCTAssertEqual(state.library.count, 1)
        XCTAssertEqual(state.library[0].title.name, "Fight Club")
        XCTAssertEqual(state.library[0].title.imdbID, "tt0137523")
        XCTAssertEqual(state.library[0].title.rating, 8.4)

        // New recommendation state defaults cleanly.
        XCTAssertTrue(state.recommendations.feedback.isEmpty)
        XCTAssertTrue(state.recommendations.onboarding.isEnabled)
        XCTAssertFalse(state.recommendations.onboarding.isPickerDismissed)
        XCTAssertNil(state.recommendations.onboarding.seededAt)
    }

    func testOldFormatBackupImportsWithoutLosingLibraryOrProgress() async throws {
        let (store, _) = try makeStore("old-backup")
        try await store.importBackup(Data(oldBackupFixture.utf8))

        let profiles = try await store.loadProfilesState()
        XCTAssertEqual(profiles.profiles.count, 1)
        XCTAssertEqual(profiles.profiles[0].name, "Main")
        XCTAssertEqual(profiles.activeProfileID?.uuidString.lowercased(), "44444444-4444-4444-4444-444444444444")

        let state = try await store.loadProfileState(id: profiles.profiles[0].id)
        XCTAssertEqual(state.watchProgress.count, 1)
        XCTAssertEqual(state.watchProgress[0].positionSeconds, 80)
        XCTAssertEqual(state.watchProgress[0].durationSeconds, 100)
        XCTAssertEqual(state.library.count, 1)
        XCTAssertEqual(state.library[0].title.name, "Fight Club")
        XCTAssertEqual(state.library[0].addedAt, Date(timeIntervalSinceReferenceDate: 700_000_200))
        XCTAssertTrue(state.recommendations.feedback.isEmpty)
        XCTAssertTrue(state.recommendations.onboarding.isEnabled)

        // The imported old backup can be re-exported with the new schema and
        // round-trips without losing anything.
        let backup = try await store.exportBackup()
        let decoded = try LocalStore.makeDecoder().decode(VesperBackup.self, from: backup)
        XCTAssertEqual(decoded.profileStates[profiles.profiles[0].id.uuidString.lowercased()], state)
    }

    func testFeedbackPersistsIsolatesBetweenProfilesAndRoundTripsBackup() async throws {
        let (store, _) = try makeStore("feedback")
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()
        let main = try XCTUnwrap(manager.activeProfile)
        let kids = try await manager.createProfile(name: "Kids")
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

        let movie = Title(tmdbID: 550, externalIDs: ExternalIDs(imdbID: "tt0137523"), name: "Fight Club", kind: .movie, genres: ["Drama"])
        let seriesSameID = Title(tmdbID: 550, name: "Series 550", kind: .series, genres: ["Sci-Fi"])
        let dismissed = Title(tmdbID: 1396, name: "Dismissed Show", kind: .series, genres: ["Drama"])
        let watched = Title(tmdbID: 27205, name: "Inception", kind: .movie, genres: ["Sci-Fi"])

        try await manager.setRecommendationFeedback(.liked, for: movie, now: date)
        try await manager.setRecommendationFeedback(.disliked, for: seriesSameID, now: date.addingTimeInterval(1))
        try await manager.setRecommendationFeedback(.dismissed, for: dismissed, now: date.addingTimeInterval(2))
        try await manager.setRecommendationFeedback(.watched, for: watched, now: date.addingTimeInterval(3))
        try await manager.dismissRecommendationPicker()
        try await manager.setRecommendationsEnabled(false)

        let mainState = manager.recommendationState
        XCTAssertEqual(mainState.feedback.count, 4)
        XCTAssertEqual(mainState.feedback(for: TitleIdentity(title: movie))?.kind, .liked)
        XCTAssertEqual(mainState.feedback(for: TitleIdentity(title: seriesSameID))?.kind, .disliked)
        XCTAssertEqual(mainState.feedback(for: TitleIdentity(title: dismissed))?.kind, .dismissed)
        XCTAssertEqual(mainState.feedback(for: TitleIdentity(title: watched))?.kind, .watched)
        XCTAssertNotNil(mainState.onboarding.seededAt)
        XCTAssertTrue(mainState.onboarding.isPickerDismissed)
        XCTAssertFalse(mainState.onboarding.isEnabled)

        // Reload from disk in a fresh manager: feedback and onboarding persist.
        let reloaded = ProfileManager(store: store)
        try await reloaded.bootstrap()
        XCTAssertEqual(reloaded.recommendationState(for: main.id), mainState)

        // Switching to another Profile isolates all recommendation state.
        try await reloaded.switchProfile(to: kids.id)
        XCTAssertTrue(reloaded.recommendationState.feedback.isEmpty)
        XCTAssertTrue(reloaded.recommendationState.onboarding.isEnabled)
        XCTAssertFalse(reloaded.recommendationState.onboarding.isPickerDismissed)
        try await reloaded.setRecommendationFeedback(.liked, for: dismissed, now: date.addingTimeInterval(4))
        XCTAssertEqual(reloaded.recommendationState.feedback.count, 1)
        XCTAssertTrue(reloaded.recommendationState(for: main.id).feedback.count == 4)

        // Backup includes recommendation state and restores it per Profile.
        let backupData = try await reloaded.exportBackup()
        let (destinationStore, _) = try makeStore("feedback-destination")
        let destination = ProfileManager(store: destinationStore)
        try await destination.importBackup(backupData)
        XCTAssertEqual(destination.recommendationState(for: main.id), mainState)
        XCTAssertEqual(destination.recommendationState(for: kids.id).feedback.count, 1)
        XCTAssertEqual(
            destination.recommendationState(for: kids.id).feedback(for: TitleIdentity(title: dismissed))?.kind,
            .liked
        )
    }

    func testDerivedCachesArePerProfileIncludedInResetAndRemovedOnDelete() async throws {
        let (store, directory) = try makeStore("caches")
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()
        let main = try XCTUnwrap(manager.activeProfile)
        let kids = try await manager.createProfile(name: "Kids")
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

        try await store.saveRecommendationCache(["main-cache"], name: "shelves.json", profileID: main.id)
        try await store.saveRecommendationCache(["kids-cache"], name: "shelves.json", profileID: kids.id)

        let mainCache = try await store.loadRecommendationCache([String].self, name: "shelves.json", profileID: main.id)
        let kidsCache = try await store.loadRecommendationCache([String].self, name: "shelves.json", profileID: kids.id)
        XCTAssertEqual(mainCache, ["main-cache"])
        XCTAssertEqual(kidsCache, ["kids-cache"])

        let mainCacheDirectory = directory
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(main.id.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("recommendations", isDirectory: true)
        let kidsDirectory = directory
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(kids.id.uuidString.lowercased(), isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mainCacheDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kidsDirectory.path))

        // Reset clears learned state and derived caches for the active Profile only.
        try await manager.setRecommendationFeedback(.liked, for: Title(tmdbID: 550, name: "Fight Club"), now: date)
        try await manager.dismissRecommendationPicker()
        try await manager.resetRecommendations()
        XCTAssertTrue(manager.recommendationState.feedback.isEmpty)
        XCTAssertFalse(manager.recommendationState.onboarding.isPickerDismissed)
        XCTAssertNil(manager.recommendationState.onboarding.seededAt)
        XCTAssertTrue(manager.recommendationState.onboarding.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mainCacheDirectory.path))
        let mainAfterReset = try await store.loadRecommendationCache([String].self, name: "shelves.json", profileID: main.id)
        XCTAssertNil(mainAfterReset)
        let kidsAfterReset = try await store.loadRecommendationCache([String].self, name: "shelves.json", profileID: kids.id)
        XCTAssertEqual(kidsAfterReset, ["kids-cache"])

        // Deleting a Profile removes its directory (including caches).
        try await manager.deleteProfile(id: kids.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kidsDirectory.path))

        // Importing a backup drops stale derived caches for restored Profiles.
        try await store.saveRecommendationCache(["stale"], name: "shelves.json", profileID: main.id)
        let backup = try await store.exportBackup()
        try await store.importBackup(backup)
        let mainAfterImport = try await store.loadRecommendationCache([String].self, name: "shelves.json", profileID: main.id)
        XCTAssertNil(mainAfterImport)
    }

    func testFeedbackReplacesPreviousKindForSameKindAwareIdentity() async throws {
        let (store, _) = try makeStore("replace")
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()
        let movie = Title(tmdbID: 550, name: "Movie 550", kind: .movie)
        let series = Title(tmdbID: 550, name: "Series 550", kind: .series)
        let date = Date(timeIntervalSinceReferenceDate: 700_000_000)

        try await manager.setRecommendationFeedback(.liked, for: movie, now: date)
        try await manager.setRecommendationFeedback(.disliked, for: series, now: date)
        XCTAssertEqual(manager.recommendationState.feedback.count, 2)

        // Changing the movie's feedback replaces only the movie record.
        try await manager.setRecommendationFeedback(.dismissed, for: movie, now: date.addingTimeInterval(5))
        XCTAssertEqual(manager.recommendationState.feedback.count, 2)
        XCTAssertEqual(manager.recommendationState.feedback(for: TitleIdentity(title: movie))?.kind, .dismissed)
        XCTAssertEqual(manager.recommendationState.feedback(for: TitleIdentity(title: series))?.kind, .disliked)

        // Clearing one identity leaves the other untouched.
        try await manager.clearRecommendationFeedback(for: TitleIdentity(title: movie))
        XCTAssertEqual(manager.recommendationState.feedback.count, 1)
        XCTAssertNil(manager.recommendationState.feedback(for: TitleIdentity(title: movie)))
        XCTAssertEqual(manager.recommendationState.feedback(for: TitleIdentity(title: series))?.kind, .disliked)
    }

    func testUnreadableRecommendationDataNeverCostsTheLibrary() throws {
        let profileID = UUID()
        let original = ProfileState(
            watchProgress: [WatchProgress(profileID: profileID, target: .title(titleID: "tmdb:1"), positionSeconds: 10, durationSeconds: 100)],
            library: [Vesper.LibraryItem(profileID: profileID, title: Title(tmdbID: 1, name: "Kept", kind: .movie))]
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any]
        )
        // A feedback kind written by some later version.
        object["recommendations"] = ["feedback": [["kind": "superliked"]]]
        object["watchedTitles"] = "nonsense"
        let decoded = try JSONDecoder().decode(ProfileState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.library.map(\.title.name), ["Kept"])
        XCTAssertEqual(decoded.watchProgress.count, 1)
        XCTAssertTrue(decoded.recommendations.feedback.isEmpty)
        XCTAssertTrue(decoded.watchedTitles.isEmpty)
    }

    func testPlayedTitleIsRememberedOnceAndOnlyImproved() {
        var state = ProfileState()
        state.rememberWatched(Title(tmdbID: -5, name: "Dune", kind: .movie, overview: "Long text"))
        state.rememberWatched(Title(tmdbID: -5, externalIDs: ExternalIDs(imdbID: "tt1160419"), name: "Dune", kind: .movie, genres: ["Action"]))
        state.rememberWatched(Title(tmdbID: -5, name: "Dune", kind: .movie))
        XCTAssertEqual(state.watchedTitles.count, 1)
        XCTAssertEqual(state.watchedTitles.first?.imdbID, "tt1160419")
        XCTAssertEqual(state.watchedTitles.first?.genres, ["Action"])
        for id in 1...400 { state.rememberWatched(Title(tmdbID: id, name: "T", kind: .movie)) }
        XCTAssertEqual(state.watchedTitles.count, ProfileState.watchedTitleLimit)
    }
}
