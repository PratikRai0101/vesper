import XCTest
@testable import Vesper

/// Videos on the pages they share with films and series.
final class PicksShelvesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_200_000)

    private func day(_ days: Double) -> Date { now.addingTimeInterval(days * 86_400) }

    private func video(_ id: String, title: String? = nil, minutes: Int = 20, published: Date? = nil) -> PickVideo {
        PickVideo(
            id: id, title: title ?? "Video \(id)", channelID: "c", channelName: "Channel", theme: .mysteries,
            published: published, seconds: minutes * 60
        )
    }

    private func summary(
        _ id: Int, _ name: String, added: Date, minutes: Int? = 90, released: String? = nil, watched: Date? = nil
    ) -> LibraryItemSummary {
        let title = Title(tmdbID: id, name: name, kind: .movie, releaseDate: released, runtimeMinutes: minutes)
        return LibraryItemSummary(
            identity: TitleIdentity(title: title), item: LibraryItem(profileID: UUID(), title: title, addedAt: added),
            status: .notStarted, completedEpisodeCount: 0, lastWatchedAt: watched, bestMatchScore: 0
        )
    }

    private func names(_ entries: [LibraryEntry]) -> [String] {
        entries.map {
            switch $0 {
            case .title(let summary): return summary.title.name
            case .video(let item): return item.video.title
            }
        }
    }

    private func mix(
        _ titles: [LibraryItemSummary], _ state: PicksState, kind: LibraryFilter = .all,
        status: LibraryStatusFilter = .all, genre: String? = nil, search: String = "", sort: LibrarySort = .recentlyAdded
    ) -> [String] {
        names(LibraryMix.entries(
            titles: LibraryIntelligence.sort(titles, by: sort), videos: LibraryVideo.all(in: state),
            kind: kind, status: status, genre: genre, searchText: search, sort: sort
        ))
    }

    func testAVideoIsNotStartedThenWatchingThenWatched() {
        var state = PicksState()
        let one = video("a", minutes: 30)
        state.setSaved(true, one, now: now)
        XCTAssertEqual(LibraryVideo.all(in: state).map(\.label), ["Not started"])
        XCTAssertEqual(state.savedForLater, one)
        XCTAssertTrue(state.started.isEmpty)

        state.record(.stopped, one, secondsWatched: 600, now: now)
        state.setPosition(600, for: "a")
        XCTAssertEqual(LibraryVideo.all(in: state).map(\.label), ["20 min left"])
        XCTAssertEqual(state.started.map(\.minutesLeft), [20])
        XCTAssertEqual(state.started.first?.fraction ?? 0, 1.0 / 3, accuracy: 0.001)
        XCTAssertNil(state.savedForLater)

        state.record(.finished, one, now: now)
        state.setPosition(nil, for: "a")
        XCTAssertEqual(LibraryVideo.all(in: state).map(\.label), ["Watched"])
        XCTAssertTrue(state.started.isEmpty)
    }

    func testEveryVideoThatWasBegunIsInContinueWatching() {
        var state = PicksState()
        let one = video("a", minutes: 30), two = video("b", minutes: 30)
        // Playing, and the app is closed before the player could be.
        state.keepPlace(300, of: one, now: now)
        XCTAssertEqual(state.started.map(\.id), ["a"])

        // Watched again after it was finished.
        state.record(.finished, two, now: now.addingTimeInterval(60))
        state.setPosition(nil, for: "b")
        XCTAssertEqual(state.started.map(\.id), ["a"])
        state.keepPlace(120, of: two, now: now.addingTimeInterval(120))
        XCTAssertEqual(state.started.map(\.id), ["b", "a"])
        XCTAssertTrue(state.isFinished("b"))
    }

    func testWatchedVideosAreKeptAfterTheirDayIsOver() {
        var state = PicksState()
        state.show(PicksEdition(day: "1", tonight: [video("a"), video("b")]))
        state.record(.finished, video("a"), now: day(-1))
        state.keepPlace(300, of: video("b"), now: now)
        state.show(PicksEdition(day: "2", tonight: [video("c")]))
        XCTAssertEqual(state.finished.map(\.id), ["a"])
        XCTAssertEqual(state.watchedByDay(now: now).map(\.day), ["Today", "Yesterday"])
        XCTAssertEqual(state.watchedByDay(now: now).map { $0.videos.map(\.id) }, [["b"], ["a"]])
        // More was done since than the events have room for.
        for index in 0..<PicksState.eventLimit { state.setSaved(true, video("s\(index)"), now: now) }
        XCTAssertFalse(state.events.contains { $0.video.id == "a" })
        XCTAssertEqual(state.status(of: video("a")), .watched)

        state.removeWatched("a")
        XCTAssertEqual(state.watched.map(\.id), ["b"])
    }

    func testWatchingAgainKeepsAVideoFinished() {
        var state = PicksState()
        state.record(.finished, video("a"), now: day(-3))
        state.keepPlace(60, of: video("a"), now: now)
        XCTAssertEqual(state.status(of: video("a")), .watching)
        state.setPosition(nil, for: "a")
        XCTAssertEqual(state.status(of: video("a")), .watched)
        XCTAssertEqual(state.watchedByDay(now: now).map(\.day), ["Today"])
    }

    func testVideosWatchedBeforeThereWasAListAreInIt() throws {
        var state = PicksState()
        state.record(.finished, video("a"), now: now)
        state.keepPlace(60, of: video("b"), now: now)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        old["watched"] = nil
        old["loved"] = nil
        let read = try JSONDecoder().decode(PicksState.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(read, state)
    }

    func testLoveAndNotForMeRuleEachOtherOut() {
        var state = PicksState()
        let one = video("a")
        state.show(PicksEdition(day: "1", tonight: [one]))
        state.setLoved(true, one, now: now)
        XCTAssertTrue(state.isLoved("a"))
        XCTAssertGreaterThan(PicksTaste(state: state, now: now).channel("c"), 0)
        state.setNotForMe(true, one, now: now)
        XCTAssertFalse(state.isLoved("a"))
        XCTAssertEqual(state.edition?.all, [])
        XCTAssertLessThan(PicksTaste(state: state, now: now).channel("c"), 0)
        state.setLoved(true, one, now: now)
        XCTAssertFalse(state.isNotForMe("a"))
        state.eraseLearned()
        XCTAssertEqual(state.loved.map(\.id), ["a"])
        state.setLoved(false, one, now: now)
        XCTAssertTrue(state.loved.isEmpty && state.events.isEmpty)
    }

    func testYouTubeCarriesOnFromTheSameSecond() {
        XCTAssertEqual(video("a-_1").youTubeURL(at: 95)?.absoluteString, "https://www.youtube.com/watch?v=a-_1&t=95s")
        XCTAssertEqual(video("a").youTubeURL(at: 3)?.absoluteString, "https://www.youtube.com/watch?v=a")
    }

    func testVideosStandWhereTheOrderPutsThem() {
        var state = PicksState()
        state.setSaved(true, video("a", title: "Beacon", minutes: 30, published: day(-400)), now: day(-3))
        state.setSaved(true, video("b", title: "Zebra", minutes: 120, published: day(-1)), now: day(-1))
        let titles = [
            summary(1, "Apple", added: day(-2), minutes: 90, released: "2020-01-01"),
            summary(2, "Middle", added: day(-4), minutes: 100, released: "2026-06-01")
        ]
        XCTAssertEqual(mix(titles, state), ["Zebra", "Apple", "Beacon", "Middle"])
        XCTAssertEqual(mix(titles, state, sort: .titleAZ), ["Apple", "Beacon", "Middle", "Zebra"])
        XCTAssertEqual(mix(titles, state, sort: .runtime), ["Beacon", "Apple", "Middle", "Zebra"])
        XCTAssertEqual(mix(titles, state, sort: .releaseDate), ["Zebra", "Middle", "Beacon", "Apple"])
        XCTAssertEqual(Set(mix(titles, state, sort: .rating).suffix(2)), ["Beacon", "Zebra"])
        XCTAssertEqual(mix([], state), ["Zebra", "Beacon"])
    }

    func testLibraryFiltersKnowVideos() {
        var state = PicksState()
        state.setSaved(true, video("a", title: "Beacon"), now: day(-3))
        let titles = [summary(1, "Apple", added: day(-2))]
        XCTAssertEqual(mix(titles, state, kind: .movies), ["Apple"])
        XCTAssertEqual(mix([], state, kind: .videos), ["Beacon"])
        XCTAssertEqual(mix(titles, state, status: .watching), ["Apple"], "Titles are filtered before they get here")
        XCTAssertEqual(mix([], state, genre: "Drama"), [])
        XCTAssertEqual(mix([], state, search: "beac"), ["Beacon"])
        XCTAssertEqual(mix([], state, search: "nothing"), [])
    }

    func testRowsOfThreeOnlyOfferVideosNothingWasDoneWith() {
        var state = PicksState()
        XCTAssertNil(state.notSeenYet)
        state.show(PicksEdition(day: "2026-12-25", tonight: ["a", "b", "c", "d"].map { video($0) }))
        XCTAssertEqual(state.notSeenYet?.id, "a")
        state.record(.finished, video("a"), now: now)
        state.setSaved(true, video("b"), now: now)
        state.setPosition(60, for: "c")
        XCTAssertEqual(state.notSeenYet?.id, "d")
    }

    func testTheFirstDozenChannelsShowEveryTheme() {
        var state = PicksState()
        XCTAssertEqual(Set(state.channelsByMix.prefix(7).map(\.theme)), Set(PickTheme.allCases))
        XCTAssertEqual(Set(state.channelsByMix), Set(state.channels))
        let own = PickChannel("UC0000000000000000000000", "Mine", .talks)
        state.addChannel(own)
        XCTAssertEqual(state.channelsByMix.first, own)
        XCTAssertEqual(state.channelsByMix.count, state.channels.count)
    }

    func testSearchLooksAtTheStartOfWordsInTitlesAndChannels() {
        let lemmino = PickChannel("UC1", "LEMMiNO", .mysteries), drew = PickChannel("UC2", "Nathaniel Drew", .buildingALife)
        func entry(_ id: String, _ title: String, views: Int = 10) -> PickFeedEntry {
            PickFeedEntry(id: id, title: title, published: now, views: views, isPopular: false)
        }
        let feeds = [
            "UC1": PickChannelFeed(entries: [
                entry("cooper", "The Search For D. B. Cooper"), entry("ufo", "The Universal S"),
                entry("short", "Cooper in a minute"), entry("live", "Cooper livestream")
            ], fetchedAt: now),
            "UC2": PickChannelFeed(entries: [entry("alone", "Living alone in the countryside", views: 99)], fetchedAt: now)
        ]
        func search(_ text: String) -> [String] {
            PicksSearch.matches(text, channels: [lemmino, drew], feeds: feeds, lengths: ["short": 60]).map(\.id)
        }
        XCTAssertEqual(search("co"), ["alone", "cooper"])
        XCTAssertEqual(search("d b cooper"), ["cooper"])
        XCTAssertEqual(search("lemmino cooper"), ["cooper"])
        XCTAssertEqual(Set(search("Lemmino")), ["cooper", "ufo"])
        XCTAssertEqual(search("ooper"), [])
        XCTAssertEqual(search("c"), [])
    }

    func testOnlyLargeStillsHaveASmallerOne() throws {
        let large = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/abc/hq720.jpg"))
        XCTAssertEqual(BlackBars.smallerStill(for: large)?.absoluteString, "https://i.ytimg.com/vi/abc/mqdefault.jpg")
        XCTAssertNil(BlackBars.smallerStill(for: try XCTUnwrap(BlackBars.smallerStill(for: large))))
        XCTAssertNil(BlackBars.smallerStill(for: try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/a.jpg"))))
    }
}
