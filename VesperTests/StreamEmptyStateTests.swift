import XCTest
@testable import Vesper

final class StreamEmptyStateTests: XCTestCase {
    private func status(_ name: String, _ outcome: StreamSourceStatus.Outcome) -> StreamSourceStatus {
        StreamSourceStatus(id: name, name: name, outcome: outcome)
    }

    func testEmptyMessageNamesWhatHadNothingAndDidNotAnswer() {
        let statuses = [
            status("Addon One", .loaded(0)),
            status("Addon Two", .loaded(0)),
            status("My home server", .timedOut)
        ]
        XCTAssertEqual(
            StreamEmptyCopy.emptyMessage(statuses: statuses, hasSources: true),
            "Two of your sources had nothing, and My home server didn’t answer."
        )
    }

    func testEmptyMessageSingleSourceCases() {
        XCTAssertEqual(
            StreamEmptyCopy.emptyMessage(
                statuses: [status("Cinema", .loaded(0))],
                hasSources: true
            ),
            "Cinema had nothing."
        )
        XCTAssertEqual(
            StreamEmptyCopy.emptyMessage(
                statuses: [status("My home server", .failed("offline"))],
                hasSources: true
            ),
            "My home server didn’t answer."
        )
        XCTAssertEqual(
            StreamEmptyCopy.emptyMessage(
                statuses: [
                    status("A", .failed("offline")),
                    status("B", .timedOut)
                ],
                hasSources: true
            ),
            "A and B didn’t answer."
        )
        XCTAssertEqual(
            StreamEmptyCopy.emptyMessage(statuses: [], hasSources: false),
            "You don’t have any sources yet. Add an Addon or Plugin in Sources."
        )
    }

    func testPendingAndCountLabels() {
        XCTAssertEqual(StreamEmptyCopy.pendingLabel(0), "Still checking sources")
        XCTAssertEqual(StreamEmptyCopy.pendingLabel(1), "Still checking 1 source")
        XCTAssertEqual(StreamEmptyCopy.pendingLabel(2), "Still checking 2 sources")
        XCTAssertEqual(StreamEmptyCopy.allStreamsTitle(24), "All 24 streams")
        XCTAssertEqual(StreamEmptyCopy.allStreamsTitle(1), "All 1 stream")
        XCTAssertEqual(StreamEmptyCopy.streamCountLabel(9), "9 streams")
        XCTAssertEqual(StreamEmptyCopy.streamCountLabel(1), "1 stream")
        XCTAssertEqual(StreamEmptyCopy.noStreamsTitle(title: Title(tmdbID: 19, name: "Metropolis")), "No streams for Metropolis yet")
        XCTAssertEqual(
            StreamEmptyCopy.vpnMessage(title: Title(tmdbID: 1, name: "The General")),
            "Every stream for The General is a torrent, and you asked Vesper to use those only with a VPN on."
        )
        let episode = Episode(titleID: "tmdb:1", seasonNumber: 1, episodeNumber: 3, name: "Llamigos")
        XCTAssertEqual(
            StreamEmptyCopy.subtitle(
                title: Title(tmdbID: 1, name: "Caminandes", kind: .series),
                episode: episode
            ),
            "Caminandes, episode 3: Llamigos"
        )
    }

    func testPlayableNowPutsFinishedDownloadsFirstAndNeverRepeatsCurrentTitle() {
        let spring = Title(tmdbID: 1, name: "Spring")
        let caminandes = Title(tmdbID: 2, name: "Caminandes", kind: .series)
        let coffee = Title(tmdbID: 3, name: "Coffee Run")
        let metropolis = Title(tmdbID: 4, name: "Metropolis")
        let planned = PlayableNowPlanner.plan(
            downloads: [spring, metropolis],
            available: [
                PlayableNowCandidate(title: spring, streamCount: 9),
                PlayableNowCandidate(title: caminandes, streamCount: 4),
                PlayableNowCandidate(title: coffee, streamCount: 9)
            ],
            excludingTitleID: metropolis.id
        )
        XCTAssertEqual(planned.map(\.title.name), ["Spring", "Caminandes", "Coffee Run"])
        XCTAssertEqual(planned.map(\.eyebrow), ["On this iPad", "4 streams", "9 streams"])
        XCTAssertEqual(planned[1].kind, .streams(4))
    }

    func testPlayableNowSkipsTitlesWithoutStreams() {
        let a = Title(tmdbID: 1, name: "A")
        let b = Title(tmdbID: 2, name: "B")
        let planned = PlayableNowPlanner.plan(
            downloads: [],
            available: [
                PlayableNowCandidate(title: a, streamCount: 0),
                PlayableNowCandidate(title: b, streamCount: 1)
            ],
            excludingTitleID: "tmdb:99"
        )
        XCTAssertEqual(planned.map(\.title.name), ["B"])
        XCTAssertEqual(planned.map(\.eyebrow), ["1 stream"])
    }
}
