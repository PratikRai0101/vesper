import XCTest
@testable import Vesper

/// The words on the player, and what the end page offers.
@MainActor
final class PlayerPagesTests: XCTestCase {
    private func movie(_ id: Int, _ name: String, backdrop: String? = "/b.jpg") -> Title {
        Title(
            tmdbID: id,
            name: name,
            kind: .movie,
            backdropPath: backdrop,
            releaseDate: "2019-04-04",
            genres: ["Animation"]
        )
    }

    private func stream(quality: String?, title: String) -> Vesper.Stream {
        Vesper.Stream(
            id: title,
            title: title,
            source: .direct(url: URL(string: "https://cdn.example.com/a.mkv")!),
            quality: quality
        )
    }

    private func pick(_ title: Title, kind: TonightPick.Kind) -> TonightPick {
        TonightPick(id: title.id, kind: kind, title: title)
    }

    // MARK: - Text

    func testTimesReadLikeAClock() {
        XCTAssertEqual(PlayerText.time(167.9), "2:47")
        XCTAssertEqual(PlayerText.time(3767), "1:02:47")
        XCTAssertEqual(PlayerText.time(-3), "0:00")
        XCTAssertEqual(PlayerText.time(.nan), "0:00")
        XCTAssertEqual(PlayerText.remaining(297), "\u{2212}4:57")
        XCTAssertEqual(PlayerText.length(80), "1 min 20 s")
        XCTAssertEqual(PlayerText.length(7200), "2 h")
    }

    func testSpeedsLoseTrailingZeros() {
        XCTAssertEqual(PlayerText.speed(1), "1×")
        XCTAssertEqual(PlayerText.speed(1.25), "1.25×")
        XCTAssertEqual(PlayerText.speed(1.5), "1.5×")
    }

    func testSublineNamesTheEpisodeAndNeverInventsAQuality() {
        let film = movie(1, "Spring")
        XCTAssertEqual(
            PlayerText.subline(title: film, episode: nil, stream: stream(quality: "4K", title: "Spring 2160p")),
            "2019 · 4K"
        )
        XCTAssertEqual(
            PlayerText.subline(title: film, episode: nil, stream: stream(quality: nil, title: "Spring")),
            "2019"
        )
        let episode = Episode(titleID: "tv:1", seasonNumber: 1, episodeNumber: 3, name: "The Pilot")
        XCTAssertEqual(
            PlayerText.subline(title: film, episode: episode, stream: stream(quality: nil, title: "x")),
            "S1 · E3 · The Pilot"
        )
    }

    func testStoppedMessageSaysWhyAndWhereYouWere() {
        XCTAssertEqual(
            PlayerText.stoppedMessage(kind: .timedOut, message: PlaybackErrorKind.timedOut.plainMessage, position: 0),
            "Its source took too long to answer."
        )
        XCTAssertEqual(
            PlayerText.stoppedMessage(kind: .notFound, message: nil, position: 167),
            "Its source no longer has this video. You were 2:47 in, and that’s where you’ll carry on."
        )
        // A message with its own words is kept.
        XCTAssertEqual(
            PlayerText.stoppedMessage(kind: .other, message: "P2P is off on this network.", position: 0),
            "P2P is off on this network."
        )
    }

    func testConnectionLineIsOneSentence() {
        XCTAssertEqual(
            PlayerText.connection(isTorrent: false, isLocal: true, stats: nil, cachedAhead: 50),
            "Plays from this iPad"
        )
        XCTAssertEqual(
            PlayerText.connection(isTorrent: false, isLocal: false, stats: nil, cachedAhead: 19),
            "Direct link, 19 s loaded ahead"
        )
    }

    func testTracksNamedByACodeShowTheirLanguage() {
        func title(_ name: String, _ language: String?) -> String {
            SubtitleAndAudioPanel.trackTitle(PlayerTrack(id: "1", name: name, language: language))
        }
        XCTAssertEqual(title("eng", "eng"), "English")
        XCTAssertEqual(title("", "es"), "Spanish")
        XCTAssertEqual(title("Commentary", "eng"), "Commentary")
        XCTAssertEqual(title("", nil), "Track")
    }

    // MARK: - Subtitle look

    func testSubtitleLookIsKeptButNotItsDelay() throws {
        let suite = "player-pages-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(SubtitleStyle.saved(in: defaults), SubtitleStyle())
        var style = SubtitleStyle()
        style.fontSize = 31
        style.isBold.toggle()
        style.delaySeconds = 2
        style.save(in: defaults)

        let saved = SubtitleStyle.saved(in: defaults)
        XCTAssertEqual(saved.fontSize, 31)
        XCTAssertEqual(saved.isBold, style.isBold)
        XCTAssertEqual(saved.delaySeconds, 0)
    }

    // MARK: - Or one more

    func testAfterAFilmTwoAlikeAndOneOfTonight() {
        let finished = movie(1, "Spring")
        let items = OneMorePlanner.plan(
            finished: finished,
            nextEpisode: nil,
            similar: [finished, movie(2, "Two", backdrop: nil), movie(3, "Three"), movie(4, "Four"), movie(5, "Five")],
            tonight: [pick(movie(9, "Nine"), kind: .newToYou)],
            watchedKeys: [TitleIdentity(title: movie(4, "Four")).key]
        )
        // Three has a wide picture, so it comes before Two. Four was watched.
        XCTAssertEqual(items.map(\.name), ["Three", "Five", "Nine"])
        XCTAssertEqual(items.map(\.label), ["Same mood", "Same mood", "New to you"])
    }

    func testAVideoFromPicksTakesTheLastPlace() {
        let video = PickVideo(id: "v", title: "V", channelID: "c", channelName: "C", theme: .soloTrips, seconds: 780)
        let items = OneMorePlanner.plan(
            finished: movie(1, "Spring"),
            nextEpisode: nil,
            similar: [movie(2, "Two"), movie(3, "Three"), movie(4, "Four")],
            tonight: [],
            video: video,
            watchedKeys: []
        )
        XCTAssertEqual(items.map(\.name), ["Two", "Three", "V"])
        XCTAssertEqual(items.last?.label, "From Picks")
        XCTAssertEqual(items.last?.detail, "13 min")
        XCTAssertEqual(items.last?.target, .video(video))
    }

    func testAfterAnEpisodeTheNextOneComesFirstAndNothingRepeats() {
        let series = Title(tmdbID: 7, name: "Show", kind: .series, backdropPath: "/s.jpg")
        let next = Episode(titleID: series.id, seasonNumber: 2, episodeNumber: 4, name: " ", runtimeMinutes: 41)
        let items = OneMorePlanner.plan(
            finished: series,
            nextEpisode: next,
            similar: [movie(3, "Three")],
            tonight: [
                pick(series, kind: .nextEpisode),
                pick(movie(3, "Three"), kind: .notStarted)
            ],
            watchedKeys: []
        )
        XCTAssertEqual(items.map(\.name), ["Episode 4", "Three"])
        XCTAssertEqual(items.first?.detail, "S2 · E4 · 41 min")
        XCTAssertEqual(items.first?.target, .episode(next))
    }
}
