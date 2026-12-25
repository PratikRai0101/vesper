import XCTest
@testable import Vesper

@MainActor
final class NavigationStateTests: XCTestCase {
    private func makeTitle(id: Int, name: String, kind: TitleKind = .movie) -> Title {
        Title(tmdbID: id, name: name, kind: kind)
    }

    private func makeProfile(name: String, updatedAt: Date, symbol: String = "person.crop.circle") -> Profile {
        Profile(name: name, avatarSymbol: symbol, createdAt: updatedAt, updatedAt: updatedAt)
    }

    private func makeAddon(name: String, enabled: Bool, id: String? = nil) -> Addon {
        Addon(
            id: id ?? name,
            name: name,
            manifestURL: URL(string: "https://example.com/\(name)/manifest.json")!,
            isEnabled: enabled
        )
    }

    private func makePlugin(name: String, enabled: Bool, id: String? = nil) -> Plugin {
        Plugin(
            id: id ?? name,
            name: name,
            scriptURL: URL(string: "https://example.com/\(name).js")!,
            isEnabled: enabled
        )
    }

    // MARK: - AppDestination

    func testBarTabsLeavePicksOutButKeepEveryReachableTab() {
        XCTAssertFalse(AppDestination.showsPicksInBar)
        XCTAssertEqual(AppDestination.barTabs, [.home, .library, .downloads])
        XCTAssertFalse(AppDestination.barTabs.contains(.picks))
        XCTAssertTrue(AppDestination.allCases.contains(.picks))
        XCTAssertTrue(AppDestination.barTabs.allSatisfy(\.isTab))
        XCTAssertEqual(AppDestination.barTabs.map(\.title), ["Home", "Library", "Downloads"])
    }

    func testRouterStartsOnHomeWithNoPath() {
        let router = AppRouter()
        XCTAssertEqual(router.selection, .home)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.showsTopBar)
        XCTAssertNil(router.currentTitleRoute)
        XCTAssertEqual(router.scrollToTopSignal, 0)
    }

    func testOpeningTabsSwitchesSelectionAndClearsPath() {
        let router = AppRouter()
        router.push(makeTitle(id: 1, name: "Spring"))
        XCTAssertFalse(router.showsTopBar)
        XCTAssertEqual(router.currentTitleRoute?.name, "Spring")

        router.open(.library)
        XCTAssertEqual(router.selection, .library)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.showsTopBar)

        router.open(.search)
        XCTAssertEqual(router.selection, .search)
        XCTAssertEqual(router.scrollToTopSignal, 0)
        router.open(.downloads)
        XCTAssertEqual(router.selection, .downloads)
    }

    func testTappingActiveTabAsksThePageToScrollToTop() {
        let router = AppRouter()
        router.open(.home)
        XCTAssertEqual(router.scrollToTopSignal, 1)
        XCTAssertEqual(router.selection, .home)
        XCTAssertTrue(router.path.isEmpty)
        router.open(.home)
        XCTAssertEqual(router.scrollToTopSignal, 2)

        router.open(.library)
        XCTAssertEqual(router.scrollToTopSignal, 2)
        router.open(.library)
        XCTAssertEqual(router.scrollToTopSignal, 3)
    }

    func testActiveTabTapDoesNotSwitchAwayFromPushedPage() {
        let router = AppRouter()
        router.open(.library)
        router.push(makeTitle(id: 2, name: "Sintel"))
        router.open(.library)
        XCTAssertEqual(router.selection, .library)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertEqual(router.scrollToTopSignal, 0)
    }

    func testPushingAndPoppingTitleRoutes() {
        let router = AppRouter()
        let first = makeTitle(id: 3, name: "Cosmos Laundromat")
        let second = makeTitle(id: 4, name: "Caminandes", kind: .series)
        router.push(first)
        router.push(second)
        XCTAssertEqual(router.path.count, 2)
        XCTAssertFalse(router.showsTopBar)
        XCTAssertEqual(router.currentTitleRoute, second)

        router.goBack()
        XCTAssertEqual(router.path.count, 1)
        XCTAssertEqual(router.currentTitleRoute, first)
        XCTAssertFalse(router.showsTopBar)
        router.goBack()
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.showsTopBar)
        router.goBack()
        XCTAssertTrue(router.path.isEmpty)
    }

    func testSourcesAndSettingsPushFullPagesAndBackReturns() {
        let router = AppRouter()
        router.open(.library)
        router.open(.sources)
        XCTAssertEqual(router.selection, .library)
        XCTAssertEqual(router.path, [.sources])
        XCTAssertFalse(router.showsTopBar)

        router.open(.settings)
        XCTAssertEqual(router.path, [.sources, .settings(.watching)])
        XCTAssertEqual(router.selection, .library)

        router.goBack()
        XCTAssertEqual(router.path, [.sources])
        router.goBack()
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertEqual(router.selection, .library)
        XCTAssertTrue(router.showsTopBar)
    }

    func testPicksCannotBeOpenedWhileHidden() {
        let router = AppRouter()
        router.open(.picks)
        XCTAssertEqual(router.selection, .home)
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertEqual(router.scrollToTopSignal, 0)
    }

    // MARK: - Account menu model

    func testAccountMenuProfilesAndCounts() {
        let sunday = Calendar.current.date(from: DateComponents(
            year: 2026, month: 1, day: 4, hour: 12
        ))!
        let monday = Calendar.current.date(from: DateComponents(
            year: 2026, month: 1, day: 5, hour: 12
        ))!
        let main = makeProfile(name: "Main", updatedAt: sunday)
        let family = makeProfile(name: "Family", updatedAt: monday, symbol: "star.circle")

        let model = AccountMenuModel(
            profiles: [main, family],
            activeProfileID: main.id,
            addons: [
                makeAddon(name: "Cinemeta", enabled: true),
                makeAddon(name: "Home server", enabled: false)
            ],
            plugins: [
                makePlugin(name: "Open films", enabled: true),
                makePlugin(name: "Archive", enabled: true),
                makePlugin(name: "Old", enabled: false)
            ],
            vpnSnapshot: P2PNetworkSnapshot(isVPNActive: true)
        )

        XCTAssertEqual(model.profiles.count, 2)
        XCTAssertEqual(model.profiles[0].name, "Main")
        XCTAssertEqual(model.profiles[0].subtitle, "Watching now")
        XCTAssertTrue(model.profiles[0].isActive)
        XCTAssertFalse(model.profiles[1].isActive)
        XCTAssertEqual(
            model.profiles[1].subtitle,
            "Last here \(AccountMenuModel.lastHere(monday, now: .now, calendar: .current))"
        )
        XCTAssertEqual(model.sourcesOnCount, 3)
        XCTAssertEqual(model.sourcesValue, "3 on")
        XCTAssertTrue(model.vpnIsOn)
        XCTAssertEqual(model.vpnValue, "On")
    }

    func testAccountMenuVPNStateAndWeekdayFormatting() {
        let profile = makeProfile(name: "Kids", updatedAt: Date(timeIntervalSince1970: 0))
        let model = AccountMenuModel(
            profiles: [profile],
            activeProfileID: nil,
            addons: [],
            plugins: [],
            vpnSnapshot: P2PNetworkSnapshot(isVPNActive: false)
        )
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertFalse(model.profiles[0].isActive)
        XCTAssertEqual(model.profiles[0].subtitle, "Last here \(AccountMenuModel.lastHere(Date(timeIntervalSince1970: 0), now: .now, calendar: .current))")
        XCTAssertEqual(model.sourcesOnCount, 0)
        XCTAssertEqual(model.sourcesValue, "0 on")
        XCTAssertFalse(model.vpnIsOn)
        XCTAssertEqual(model.vpnValue, "Off")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let sunday = calendar.date(from: DateComponents(year: 2026, month: 1, day: 4, hour: 12))!
        let day: TimeInterval = 86_400
        func words(_ days: Double) -> String {
            AccountMenuModel.lastHere(sunday, now: sunday.addingTimeInterval(days * day), calendar: calendar)
        }
        XCTAssertEqual(words(0), "today")
        XCTAssertEqual(words(1), "yesterday")
        XCTAssertEqual(words(3), "on Sunday")
        XCTAssertFalse(words(8).contains("Sunday"))
        XCTAssertTrue(words(8).hasPrefix("on "))
        XCTAssertEqual(AccountMenuModel.profileSubtitle(for: profile, isActive: true), "Watching now")
        XCTAssertEqual(
            AccountMenuModel.profileSubtitle(for: profile, isActive: false, now: profile.updatedAt),
            "Last here today"
        )
    }
}
