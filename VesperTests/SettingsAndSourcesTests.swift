import XCTest
@testable import Vesper

final class SettingsAndSourcesTests: XCTestCase {
    private func addon(
        _ resources: [String],
        types: [String] = [],
        catalogs: [String] = []
    ) -> Addon {
        Addon(
            id: "a", name: "A", manifestURL: URL(string: "https://a.example/manifest.json")!,
            resources: resources, types: types,
            catalogs: catalogs.map { AddonCatalog(id: "c", type: $0, name: "C") }
        )
    }

    // MARK: - What a source gives

    func testSourceTextSaysWhatEachAddonBrings() {
        XCTAssertEqual(SourceCopy.gives(addon(["catalog", "meta"], types: ["movie"], catalogs: ["movie"])), "Posters and descriptions")
        XCTAssertEqual(SourceCopy.gives(addon(["catalog"], types: ["movie"], catalogs: ["movie"])), "Films")
        XCTAssertEqual(SourceCopy.gives(addon(["catalog"], types: ["movie", "series"], catalogs: ["movie"])), "Films and series")
        XCTAssertEqual(SourceCopy.gives(addon(["stream"], types: ["movie", "series"])), "Streams")
        XCTAssertEqual(SourceCopy.gives(addon(["subtitles"], types: ["movie"])), "Subtitles")
        XCTAssertEqual(
            SourceCopy.gives(addon(["catalog", "meta", "stream"], types: ["movie", "series"], catalogs: ["movie"])),
            "Films, series and streams"
        )
        XCTAssertEqual(SourceCopy.gives(addon([])), "Addon")
        XCTAssertEqual(SourceCopy.preview(addon(["catalog", "stream"], types: ["movie"])), "Addon · films and streams")
        XCTAssertEqual(SourceCopy.preview(addon([])), "Addon")
    }

    func testPluginTextNamesItsRepository() {
        let repository = PluginRepository(id: "r", name: "Studio plugins", manifestURL: URL(string: "https://r.example/repo.json")!)
        var plugin = Plugin(id: "p", repositoryID: "r", name: "Open films", scriptURL: URL(string: "https://r.example/p.js")!)
        XCTAssertEqual(SourceCopy.gives(plugin, repositories: [repository]), "Streams, from “Studio plugins”")
        plugin.repositoryID = nil
        XCTAssertEqual(SourceCopy.gives(plugin, repositories: [repository]), "Streams")
    }

    private func item(_ outcome: ImportItemOutcome, _ kind: ImportSourceKind = .stremioAddon) -> ImportItemResult {
        ImportItemResult(id: UUID().uuidString, label: "x", urlString: nil, kind: kind, outcome: outcome)
    }

    func testDoneTitleCountsOnlyWhatIsNew() {
        XCTAssertEqual(SourceCopy.doneTitle(.init(items: [item(.installed), item(.installed), item(.alreadyPresent), item(.failed)])), "Added 2 addons")
        XCTAssertEqual(SourceCopy.doneTitle(.init(items: [item(.installed)])), "Added 1 addon")
        XCTAssertEqual(SourceCopy.doneTitle(.init(items: [item(.installed, .pluginRepository), item(.installed, .pluginRepository)])), "Added 2 plugin repositories")
        XCTAssertEqual(SourceCopy.doneTitle(.init(items: [item(.installed), item(.installed, .pluginRepository)])), "Added 2 sources")
        XCTAssertEqual(SourceCopy.doneTitle(.init(items: [item(.alreadyPresent)])), "Nothing new to add")
        XCTAssertEqual(SourceCopy.doneTitle(.init(items: [item(.failed)])), "Nothing was added")
        XCTAssertNil(SourceCopy.doneSubtitle(.init(items: [item(.failed)])))
    }

    func testShortAddressDropsTheParts() {
        XCTAssertEqual(SourceCopy.shortAddress("https://example.com/news"), "example.com/news")
        XCTAssertEqual(SourceCopy.shortAddress("https://films.example.org/manifest.json"), "films.example.org")
        XCTAssertEqual(SourceCopy.shortAddress("hello"), "hello")
    }

    // MARK: - Settings

    func testTorrentStatusFollowsTheGuard() {
        let off = P2PNetworkSnapshot(isVPNActive: false)
        let on = P2PNetworkSnapshot(isVPNActive: true)
        let mobile = P2PNetworkSnapshot(isCellular: true, isWiFi: false, isVPNActive: true)
        XCTAssertEqual(TorrentStatusCopy.text(for: .blocked(.vpnRequired), network: off), "Torrents wait until it’s on.")
        XCTAssertEqual(TorrentStatusCopy.text(for: .allowed, network: on), "Torrents are going through it.")
        XCTAssertEqual(TorrentStatusCopy.text(for: .allowed, network: off), "Torrents use your own connection.")
        XCTAssertEqual(TorrentStatusCopy.text(for: .blocked(.wifiRequired), network: mobile), "Torrents wait until you’re on Wi-Fi.")
        XCTAssertEqual(
            TorrentStatusCopy.text(for: .allowed, network: P2PNetworkSnapshot(isConnected: false)),
            "This iPad is offline."
        )
    }

    func testSpaceKeepsAnUnusualLimitAndASliverVisible() {
        XCTAssertEqual(SpaceSummary.limitChoices(current: 30), [5, 10, 20, 30, 50, 100])
        XCTAssertEqual(SpaceSummary.limitChoices(current: 42), [5, 10, 20, 30, 42, 50, 100])
        let space = SpaceSummary(downloadsBytes: 1, cacheBytes: 0, freeBytes: 1_000_000)
        XCTAssertEqual(space.downloadsFraction, 0.01)
        XCTAssertEqual(space.cacheFraction, 0)
        let nothing = SpaceSummary(downloadsBytes: 0, cacheBytes: 0, freeBytes: 0)
        XCTAssertEqual(nothing.downloadsFraction, 0)
    }

    func testLanguageNames() {
        XCTAssertEqual(LanguageChoice.audioName(nil), "Original")
        XCTAssertEqual(LanguageChoice.audioName("hi"), "Hindi")
        XCTAssertEqual(LanguageChoice.audioName("nl"), "Dutch")
        XCTAssertEqual(LanguageChoice.subtitleName(nil), "Same as this iPad")
        XCTAssertEqual(LanguageChoice.subtitleName(SubtitleTrackMatcher.offPreference), "Off")
    }

    func testTrackerStatus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(TrackerCopy.status(isSignedIn: false, lastSyncedAt: now, now: now), "Not signed in.")
        XCTAssertEqual(TrackerCopy.status(isSignedIn: true, lastSyncedAt: nil, now: now), "Signed in. Not synced yet.")
        XCTAssertEqual(TrackerCopy.status(isSignedIn: true, lastSyncedAt: now.addingTimeInterval(-20), now: now), "Signed in. Synced just now.")
        XCTAssertEqual(TrackerCopy.status(isSignedIn: true, lastSyncedAt: now.addingTimeInterval(-300), now: now), "Signed in. Synced 5 minutes ago.")
    }

    func testBackupSummaryNamesDateProfilesAndSources() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        let backup = VesperBackup(
            exportedAt: day,
            profiles: ProfilesState(profiles: [Profile(name: "A"), Profile(name: "B")]),
            shared: SharedState(addons: [addon(["stream"])]),
            profileStates: [:]
        )
        XCTAssertEqual(BackupSummary.text(for: backup, now: day, calendar: calendar), "21 December · 2 profiles, 1 source")
        let later = calendar.date(byAdding: .month, value: 2, to: day)!
        XCTAssertEqual(BackupSummary.text(for: backup, now: later, calendar: calendar), "21 December 2026 · 2 profiles, 1 source")
    }

    func testTrackerCodeFallsBackToTheServicePage() {
        let trakt = TrackerCode(TraktDeviceCode(deviceCode: "d", userCode: "AB12", expiresIn: 600, interval: 0))
        XCTAssertEqual(trakt.url.host, "trakt.tv")
        XCTAssertEqual(trakt.interval, 1)
        XCTAssertEqual(trakt.lifetimeText, "10 minutes")
        XCTAssertEqual(TrackerCode(SimklPinCode(userCode: "XY34")).lifetimeText, "15 minutes")
    }

    func testSigningOutOfOneServiceKeepsTheOther() {
        var profile = Profile(name: "A")
        profile.traktCredentials = TrackerCredentials(accessToken: "t")
        profile.simklCredentials = TrackerCredentials(accessToken: "s")
        TrackerService.trakt.setCredentials(nil, on: &profile)
        XCTAssertFalse(TrackerService.trakt.isSignedIn(profile))
        XCTAssertTrue(TrackerService.simkl.isSignedIn(profile))
        XCTAssertFalse(TrackerService.simkl.isSignedIn(nil))
    }
}

final class ProfileFacesTests: XCTestCase {
    func testProfilesWithoutAPictureNeverShareAFace() {
        let day = Date()
        let profiles = (0..<4).map { _ in Profile(name: "P", createdAt: day) }
        let shown = profiles.map { ProfilePicture.shown(for: $0, among: profiles) }
        XCTAssertEqual(Set(shown).count, 4)
    }

    func testAChosenFaceIsNotGivenToAnyoneElse() {
        var chooser = Profile(name: "A")
        chooser.picture = .builtIn("franck")
        let other = Profile(name: "B")
        XCTAssertEqual(ProfilePicture.shown(for: chooser, among: [chooser, other]), .builtIn("franck"))
        XCTAssertNotEqual(ProfilePicture.shown(for: other, among: [chooser, other]), .builtIn("franck"))
        XCTAssertFalse([chooser, other].map { ProfilePicture.shown(for: $0, among: [chooser, other]) }
            .contains(ProfilePicture.suggestion(among: [chooser, other])))
    }

    func testAProfileSavedBeforePicturesStillLoads() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: LocalStore.makeEncoder().encode(Profile(name: "Main"))) as? [String: Any])
        object["picture"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try LocalStore.makeDecoder().decode(Profile.self, from: data).picture)
        var chosen = Profile(name: "B")
        chosen.picture = .person(path: "/a.jpg", name: "Someone")
        let again = try LocalStore.makeDecoder().decode(Profile.self, from: LocalStore.makeEncoder().encode(chosen))
        XCTAssertEqual(again.picture, chosen.picture)
    }

    func testFacesGoRoundTheCastsWithoutRepeats() {
        func person(_ id: Int, _ path: String? = "/x.jpg") -> CastMember {
            CastMember(id: id, name: "\(id)", profilePath: path)
        }
        let people = ProfileFacesLoader.pick(from: [[person(1), person(2)], [person(1), person(3, nil), person(4)]], limit: 3)
        XCTAssertEqual(people.map(\.id), [1, 2, 4])
    }
}

final class WelcomeRulesTests: XCTestCase {
    func testOnlyAnEmptyAppStartsFromHello() {
        XCTAssertEqual(WelcomeRules.start(isFinished: false, savedStep: nil, contents: .init()), .hello)
        XCTAssertNil(WelcomeRules.start(isFinished: true, savedStep: nil, contents: .init()))
        XCTAssertNil(WelcomeRules.start(isFinished: false, savedStep: nil, contents: .init(hasFilmKey: true)))
        XCTAssertNil(WelcomeRules.start(isFinished: false, savedStep: nil, contents: .init(hasSources: true)))
        XCTAssertNil(WelcomeRules.start(isFinished: false, savedStep: nil, contents: .init(hasTitles: true)))
        XCTAssertNil(WelcomeRules.start(isFinished: false, savedStep: nil, contents: .init(profileCount: 2)))
    }

    func testSetupContinuesWhereItWasLeft() {
        XCTAssertEqual(WelcomeRules.start(isFinished: false, savedStep: 2, contents: .init(hasFilmKey: true)), .sources)
        XCTAssertEqual(WelcomeRules.start(isFinished: false, savedStep: 0, contents: .init()), .hello)
        XCTAssertNil(WelcomeRules.start(isFinished: false, savedStep: 9, contents: .init(hasFilmKey: true)))
    }

    func testPicksTakeTurnsAndSkipTitlesWithoutAPoster() {
        func title(_ id: Int, _ poster: String? = "/p.jpg") -> Title {
            Title(tmdbID: id, name: "\(id)", posterPath: poster)
        }
        let mixed = WelcomePicks.mix([[title(1), title(2, nil), title(3)], [title(4), title(1)]])
        XCTAssertEqual(mixed.map(\.tmdbID), [1, 4, 3])
        XCTAssertEqual(WelcomePicks.countText(2), "2 of 3 picked")
        XCTAssertEqual(WelcomePicks.countText(4), "4 picked")
    }
}
