import XCTest
@testable import Vesper

final class PlayTargetTests: XCTestCase {
    private let titleID = "tmdb:7"

    private func episode(_ season: Int, _ number: Int, airs: String? = nil) -> Episode {
        Episode(
            titleID: titleID,
            seasonNumber: season,
            episodeNumber: number,
            name: "S\(season)E\(number)",
            airDate: airs
        )
    }

    private func progress(_ season: Int, _ number: Int, done: Bool, of title: String = "tmdb:7") -> WatchProgress {
        WatchProgress(
            profileID: UUID(),
            target: .episode(titleID: title, seasonNumber: season, episodeNumber: number),
            positionSeconds: 50,
            durationSeconds: 100,
            isCompleted: done
        )
    }

    private func finder(_ progress: [WatchProgress], _ seasons: [Int: [Episode]]) -> PlayTargetFinder {
        PlayTargetFinder(titleID: titleID, watchProgress: progress, episodes: { seasons[$0] ?? [] })
    }

    private var seasons: [Int: [Episode]] {
        [1: [episode(1, 1), episode(1, 2)], 2: [episode(2, 1), episode(2, 2, airs: "2030-01-01")]]
    }

    func testNewSeriesStartsAtTheFirstEpisode() async {
        let target = await finder([progress(4, 4, done: false, of: "tmdb:8")], seasons).find()
        XCTAssertEqual(target, PlayTarget(episode: episode(1, 1), nextEpisode: episode(1, 2)))
    }

    func testEpisodeInProgressComesBeforeTheNextOne() async {
        let target = await finder([progress(2, 1, done: true), progress(1, 2, done: false)], seasons).find()
        XCTAssertEqual(target, PlayTarget(episode: episode(1, 2), nextEpisode: episode(2, 1)))
    }

    func testContinuesIntoTheNextSeason() async {
        let target = await finder([progress(1, 2, done: true)], seasons).find()
        XCTAssertEqual(target?.episode, episode(2, 1))
    }

    func testNothingToPlayBeforeTheNextEpisodeAirs() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let target = await finder([progress(2, 1, done: true)], seasons).find(now: now)
        XCTAssertNil(target)
        let finished = await finder([progress(2, 2, done: true)], seasons).find(now: now)
        XCTAssertNil(finished)
    }

    func testGivenEpisodePlaysWithoutAnEpisodeList() async {
        let target = await finder([], [:]).find((season: 3, number: 5))
        XCTAssertEqual(target?.episode?.seasonNumber, 3)
        XCTAssertEqual(target?.episode?.episodeNumber, 5)
        XCTAssertNil(target?.nextEpisode)
    }
}
