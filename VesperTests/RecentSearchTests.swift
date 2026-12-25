import XCTest
@testable import Vesper

@MainActor
final class RecentSearchTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() async throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    private func makeManager(_ label: String) async throws -> ProfileManager {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperRecentSearch-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        let manager = ProfileManager(store: LocalStore(baseDirectory: directory))
        try await manager.bootstrap()
        return manager
    }

    func testRecentSearchesAreNewestFirstTrimmedAndCaseInsensitive() async throws {
        let manager = try await makeManager("order")
        try await manager.recordRecentSearch("  cosmos ")
        try await manager.recordRecentSearch("swiss alps")
        try await manager.recordRecentSearch("COSMOS")
        try await manager.recordRecentSearch("   ")
        XCTAssertEqual(manager.recentSearches, ["COSMOS", "swiss alps"])

        for index in 0..<10 {
            try await manager.recordRecentSearch("query \(index)")
        }
        XCTAssertEqual(manager.recentSearches.count, 8)
        XCTAssertEqual(manager.recentSearches.first, "query 9")
        XCTAssertFalse(manager.recentSearches.contains("query 0"))
    }

    func testANextEpisodeTakenOffTheRowStaysOffAfterReopening() async throws {
        let manager = try await makeManager("hidden-next")
        try await manager.hideNextEpisode("series:1:s1e2")
        try await manager.hideNextEpisode("series:1:s1e2")
        XCTAssertEqual(manager.activeProfileState.hiddenNextEpisodes, ["series:1:s1e2"])
        let reopened = ProfileManager(store: LocalStore(baseDirectory: temporaryDirectories[0]))
        try await reopened.bootstrap()
        XCTAssertEqual(reopened.activeProfileState.hiddenNextEpisodes, ["series:1:s1e2"])
    }

    func testRecentSearchesArePerProfile() async throws {
        let manager = try await makeManager("profiles")
        let mainID = try XCTUnwrap(manager.activeProfileID)
        try await manager.recordRecentSearch("cosmos")
        let kids = try await manager.createProfile(name: "Kids")
        try await manager.switchProfile(to: kids.id)
        XCTAssertTrue(manager.recentSearches.isEmpty)
        try await manager.recordRecentSearch("spring")
        XCTAssertEqual(manager.recentSearches, ["spring"])

        try await manager.switchProfile(to: mainID)
        XCTAssertEqual(manager.recentSearches, ["cosmos"])
    }

    func testRecentSearchesRemoveOneAndAll() async throws {
        let manager = try await makeManager("remove")
        try await manager.recordRecentSearch("cosmos")
        try await manager.recordRecentSearch("spring")
        try await manager.recordRecentSearch("sintel")

        try await manager.removeRecentSearch("SPRING")
        XCTAssertEqual(manager.recentSearches, ["sintel", "cosmos"])

        try await manager.clearRecentSearches()
        XCTAssertTrue(manager.recentSearches.isEmpty)
    }

    func testOldStateWithoutRecentSearchesStillDecodes() throws {
        let json = """
        {"watchProgress":[],"library":[],"watchedTitles":[],"rememberedStreams":[]}
        """
        let state = try JSONDecoder().decode(ProfileState.self, from: Data(json.utf8))
        XCTAssertTrue(state.recentSearches.isEmpty)
        XCTAssertTrue(state.library.isEmpty)
    }
}
