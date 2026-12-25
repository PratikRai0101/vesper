import XCTest
@testable import Vesper

final class NextUpPlannerTests: XCTestCase {
    private let profileID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15

    private func day(_ string: String) -> Date {
        LibraryIntelligence.parseDay(string)!
    }

    private func seriesTitle(_ id: Int, _ name: String) -> Title {
        Title(tmdbID: id, name: name, kind: .series)
    }

    private func episode(
        _ season: Int,
        _ number: Int,
        name: String? = nil,
        airDate: String?
    ) -> NextUpEpisode {
        NextUpEpisode(
            seasonNumber: season,
            episodeNumber: number,
            name: name ?? "Episode \(number)",
            airDate: airDate.map { day($0) },
            airDateText: airDate
        )
    }

    private func progress(
        series: Title,
        season: Int,
        episode: Int,
        completed: Bool,
        at date: Date
    ) -> WatchProgress {
        WatchProgress(
            profileID: profileID,
            target: .episode(titleID: series.id, seasonNumber: season, episodeNumber: episode),
            positionSeconds: completed ? 100 : 40,
            durationSeconds: 100,
            isCompleted: completed,
            updatedAt: date
        )
    }

    func testNextUpHandlesSeasonRollover() {
        let show = seriesTitle(100, "Rollover Show")
        let state = ProfileState(
            watchProgress: [
                progress(series: show, season: 1, episode: 1, completed: true, at: now.addingTimeInterval(-3000)),
                progress(series: show, season: 1, episode: 2, completed: true, at: now.addingTimeInterval(-2000))
            ]
        )
        let episodes = [
            episode(1, 1, airDate: "2026-01-01"),
            episode(1, 2, airDate: "2026-01-08"),
            episode(2, 1, name: "Season Two Premiere", airDate: "2026-12-01"),
            episode(2, 2, name: "Future", airDate: "2027-02-01")
        ]
        let key = TitleIdentity(title: show).key
        let nextUp = NextUpPlanner.nextUp(
            profileState: state,
            episodesBySeries: [key: episodes],
            seriesTitles: [key: show],
            now: now
        )
        XCTAssertEqual(nextUp.count, 1)
        XCTAssertEqual(nextUp[0].seasonNumber, 2)
        XCTAssertEqual(nextUp[0].episodeNumber, 1)
        XCTAssertEqual(nextUp[0].episodeName, "Season Two Premiere")
        XCTAssertEqual(nextUp[0].lastWatchedSeason, 1)
        XCTAssertEqual(nextUp[0].lastWatchedEpisode, 2)
        XCTAssertEqual(nextUp[0].series.name, show.name)
    }

    func testNextUpSkipsUnairedNextEpisodeAndInProgressEpisodes() {
        let show = seriesTitle(101, "Airing Show")
        let key = TitleIdentity(title: show).key
        let episodes = [
            episode(1, 1, airDate: "2026-12-01"),
            episode(1, 2, airDate: "2027-02-01") // unaired
        ]
        let completedState = ProfileState(
            watchProgress: [progress(series: show, season: 1, episode: 1, completed: true, at: now)]
        )
        let unaired = NextUpPlanner.nextUp(
            profileState: completedState,
            episodesBySeries: [key: episodes],
            seriesTitles: [key: show],
            now: now
        )
        XCTAssertTrue(unaired.isEmpty, "Next Episode has not aired yet")

        // Unknown air dates are treated as aired.
        let unknownAirDate = NextUpPlanner.nextUp(
            profileState: completedState,
            episodesBySeries: [key: [
                episode(1, 1, airDate: "2026-12-01"),
                episode(1, 2, airDate: nil)
            ]],
            seriesTitles: [key: show],
            now: now
        )
        XCTAssertEqual(unknownAirDate.first?.episodeNumber, 2)

        // In-progress last Episode is Continue Watching, not Next Up.
        let inProgressState = ProfileState(
            watchProgress: [progress(series: show, season: 1, episode: 1, completed: false, at: now)]
        )
        let inProgress = NextUpPlanner.nextUp(
            profileState: inProgressState,
            episodesBySeries: [key: [
                episode(1, 1, airDate: "2026-12-01"),
                episode(1, 2, airDate: "2026-12-08")
            ]],
            seriesTitles: [key: show],
            now: now
        )
        XCTAssertTrue(inProgress.isEmpty)
    }

    func testNextUpIgnoresSpecialsAndMissingMetadata() {
        let show = seriesTitle(102, "Special Show")
        let key = TitleIdentity(title: show).key
        let state = ProfileState(
            watchProgress: [progress(series: show, season: 1, episode: 2, completed: true, at: now)]
        )
        let episodes = [
            episode(0, 1, airDate: "2026-01-01"),
            episode(1, 1, airDate: "2026-01-01"),
            episode(1, 2, airDate: "2026-01-08"),
            episode(1, 3, airDate: "2026-01-15")
        ]
        let nextUp = NextUpPlanner.nextUp(
            profileState: state,
            episodesBySeries: [key: episodes],
            seriesTitles: [key: show],
            now: now
        )
        XCTAssertEqual(nextUp.map { "\($0.seasonNumber)x\($0.episodeNumber)" }, ["1x3"])

        // Missing Episode list or series Title yields no Next Up entry.
        XCTAssertTrue(
            NextUpPlanner.nextUp(
                profileState: state,
                episodesBySeries: [:],
                seriesTitles: [key: show],
                now: now
            ).isEmpty
        )
        XCTAssertTrue(
            NextUpPlanner.nextUp(
                profileState: state,
                episodesBySeries: [key: episodes],
                seriesTitles: [:],
                now: now
            ).isEmpty
        )
    }

    func testContinueRowOffersTheNextEpisodeOfEverySeriesByLastWatched() {
        let film = Title(tmdbID: 1, name: "Film", kind: .movie)
        let unfinished = ContinueWatchingEntry(
            progress: WatchProgress(
                profileID: profileID, target: .title(titleID: film.id),
                positionSeconds: 60, durationSeconds: 600, updatedAt: now.addingTimeInterval(-500)
            ),
            title: film, episodeTag: nil
        )
        func next(_ id: Int, _ name: String, _ episode: Int, at date: Date) -> NextUpItem {
            let series = seriesTitle(id, name)
            return NextUpItem(
                identity: TitleIdentity(title: series), series: series, seasonNumber: 1,
                episodeNumber: episode, episodeName: "", lastWatchedSeason: 1,
                lastWatchedEpisode: episode - 1, lastWatchedAt: date
            )
        }
        let row = ContinueWatchingEntry.row(
            unfinished: [unfinished],
            nextUp: [
                next(201, "Just finished", 5, at: now),
                next(202, "Earlier today", 2, at: now.addingTimeInterval(-1_000))
            ],
            profileID: profileID
        )
        XCTAssertEqual(row.map(\.title.name), ["Just finished", "Film", "Earlier today"])
        XCTAssertEqual(row.last?.resumeLabel, "Next episode · S1 · E2")
        XCTAssertEqual(
            row.last?.progress.target,
            .episode(titleID: seriesTitle(202, "").id, seasonNumber: 1, episodeNumber: 2)
        )
    }

    func testNextUpSortsByMostRecentActivity() {
        let older = seriesTitle(103, "Older")
        let newer = seriesTitle(104, "Newer")
        let oldKey = TitleIdentity(title: older).key
        let newKey = TitleIdentity(title: newer).key
        let state = ProfileState(
            watchProgress: [
                progress(series: older, season: 1, episode: 1, completed: true, at: now.addingTimeInterval(-50_000)),
                progress(series: newer, season: 1, episode: 1, completed: true, at: now.addingTimeInterval(-1_000))
            ]
        )
        let allEpisodes = [
            oldKey: [episode(1, 1, airDate: "2026-01-01"), episode(1, 2, airDate: "2026-01-08")],
            newKey: [episode(1, 1, airDate: "2026-01-01"), episode(1, 2, airDate: "2026-01-08")]
        ]
        let titles = [oldKey: older, newKey: newer]
        let nextUp = NextUpPlanner.nextUp(
            profileState: state,
            episodesBySeries: allEpisodes,
            seriesTitles: titles,
            now: now
        )
        XCTAssertEqual(nextUp.map(\.series.name), ["Newer", "Older"])
    }

    func testAiringInfoCountsAiredEpisodesAndNextUpcoming() {
        let episodes = [
            episode(1, 1, airDate: "2026-12-01"),
            episode(1, 2, airDate: "2026-12-08"),
            episode(1, 3, airDate: nil),
            episode(1, 4, airDate: "2027-02-01")
        ]
        let info = NextUpPlanner.airingInfo(episodes: episodes, now: now, fetchedAt: now)
        XCTAssertEqual(info.airedEpisodeCount, 3)
        XCTAssertEqual(info.totalEpisodeCount, 4)
        XCTAssertEqual(info.nextEpisodeSeason, 1)
        XCTAssertEqual(info.nextEpisodeNumber, 4)
        XCTAssertEqual(info.nextEpisodeAirDate, day("2027-02-01"))
        XCTAssertEqual(info.fetchedAt, now)

        let empty = NextUpPlanner.airingInfo(episodes: [], now: now, fetchedAt: now)
        XCTAssertNil(empty.airedEpisodeCount)
        XCTAssertNil(empty.totalEpisodeCount)
        XCTAssertNil(empty.nextEpisodeSeason)

        // Specials are excluded from regular-season counts.
        let withSpecial = NextUpPlanner.airingInfo(
            episodes: episodes + [episode(0, 1, airDate: "2025-01-01")],
            now: now,
            fetchedAt: now
        )
        XCTAssertEqual(withSpecial.airedEpisodeCount, 3)
        XCTAssertEqual(withSpecial.totalEpisodeCount, 4)
    }
}
