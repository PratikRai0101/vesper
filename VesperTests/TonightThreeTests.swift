import XCTest
@testable import Vesper

final class TonightThreeTests: XCTestCase {
    private let profileID = UUID(uuidString: "66666666-6666-6666-6666-666666666666")!

    private func movie(_ id: Int, _ name: String, genre: String = "Fantasy", year: String = "2015", runtime: Int = 12, overview: String = "") -> Title {
        Title(
            tmdbID: id,
            name: name,
            kind: .movie,
            overview: overview,
            releaseDate: "\(year)-01-01",
            genres: [genre],
            runtimeMinutes: runtime
        )
    }

    private func series(_ id: Int, _ name: String) -> Title {
        Title(tmdbID: id, name: name, kind: .series)
    }

    private func ranked(_ title: Title, reason: RecommendationReason = .becauseYouLiked(seedName: "Sprite Fright")) -> RankedTitle {
        let identity = TitleIdentity(title: title)
        return RankedTitle(
            identity: identity,
            title: title,
            features: TitleTasteFeatures.base(from: title),
            score: 1,
            featureSimilarity: 0.8,
            negativePenalty: 0,
            seedAffinity: 0.5,
            ratingQuality: 0.5,
            recency: 0.5,
            reason: reason
        )
    }

    private func progress(
        title: Title,
        movie: Bool = true,
        season: Int = 1,
        episode: Int = 1,
        position: Double,
        duration: Double,
        completed: Bool = false,
        at date: Date
    ) -> WatchProgress {
        let target: WatchTarget = movie
            ? .title(titleID: title.id)
            : .episode(titleID: title.id, seasonNumber: season, episodeNumber: episode)
        return WatchProgress(
            profileID: profileID,
            target: target,
            positionSeconds: position,
            durationSeconds: duration,
            isCompleted: completed,
            updatedAt: date
        )
    }

    private func tuesday() -> Date {
        var calendar = Calendar.current
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2026, month: 1, day: 6, hour: 12))!
    }

    private func makeNextUp(
        series: Title,
        season: Int = 3,
        episode: Int = 3,
        name: String = "Llamigos",
        lastWatchedName: String? = "Gran Dillama",
        lastWatchedAt: Date? = nil,
        stillPath: String? = "/still.jpg"
    ) -> NextUpItem {
        NextUpItem(
            identity: TitleIdentity(title: series),
            series: series,
            seasonNumber: season,
            episodeNumber: episode,
            episodeName: name,
            stillPath: stillPath,
            lastWatchedSeason: season,
            lastWatchedEpisode: max(1, episode - 1),
            lastWatchedEpisodeName: lastWatchedName,
            lastWatchedAt: lastWatchedAt
        )
    }

    // MARK: - Choosing the three

    func testChoosesFinishThenNextEpisodeThenNewToYou() {
        let spring = movie(1, "Spring", genre: "Animation", year: "2019", runtime: 8, overview: "A girl plants a seed.")
        let caminandes = series(2, "Caminandes")
        let cosmos = movie(3, "Cosmos Laundromat", overview: "A suicidal sheep meets a salesman who offers him any life he likes.")
        let extra = movie(4, "Elephants Dream", overview: "Two brothers explore a strange machine.")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let state = ProfileState(
            watchProgress: [
                progress(
                    title: spring,
                    position: 172.8,
                    duration: 480,
                    at: now
                )
            ]
        )
        let input = TonightThreeInput(
            profileState: state,
            resolvedTitles: [spring.id: spring],
            nextUp: [makeNextUp(series: caminandes, lastWatchedAt: tuesday())],
            recommendations: [ranked(cosmos), ranked(extra)],
            now: now
        )

        let plan = TonightThreePlanner.plan(input)
        XCTAssertEqual(plan.initial.count, 3)
        XCTAssertEqual(plan.initial.map(\.kind), [.finish, .nextEpisode, .newToYou])
        XCTAssertEqual(plan.initial.map(\.title.name), ["Spring", "Caminandes", "Cosmos Laundromat"])
        XCTAssertEqual(plan.initial.map(\.eyebrow), ["Finish it", "Next episode", "New to you"])

        let finish = plan.initial[0]
        XCTAssertEqual(finish.progress ?? 0, 0.36, accuracy: 0.001)
        XCTAssertEqual(finish.heroSubline, "5 of 8 min left")
        XCTAssertEqual(finish.heroSentence, "Starts where you stopped.")
        XCTAssertEqual(finish.shortLeftLabel, "5 min left")
        var barelyStarted = finish
        barelyStarted.positionSeconds = 3
        XCTAssertEqual(barelyStarted.heroSubline, "8 min left")

        let next = plan.initial[1]
        XCTAssertEqual(next.heroSubline, "Episode 3 · Llamigos")
        XCTAssertEqual(next.heroSentence, "You finished Gran Dillama on Tuesday.")
        XCTAssertEqual(next.episodeTag, "S3 · E3")
        XCTAssertEqual(next.stillPath, "/still.jpg")

        let new = plan.initial[2]
        XCTAssertEqual(new.heroSubline, "Fantasy · 2015 · 12 min")
        XCTAssertEqual(new.heroSentence, "A suicidal sheep meets a salesman who offers him any life he likes.")
        XCTAssertEqual(plan.others.map(\.title.name), ["Elephants Dream"])
        XCTAssertTrue(plan.others.allSatisfy { $0.kind == .newToYou })
    }

    func testUsesNextUpPlannerOutputIncludingLastWatchedEpisodeNameAndDate() {
        let show = series(210, "Caminandes")
        let now = tuesday().addingTimeInterval(3600 * 24 * 30)
        let lastFinished = progress(
            title: show,
            movie: false,
            season: 1,
            episode: 2,
            position: 100,
            duration: 100,
            completed: true,
            at: tuesday()
        )
        let state = ProfileState(watchProgress: [lastFinished])
        let episodes = [
            NextUpEpisode(seasonNumber: 1, episodeNumber: 1, name: "First", overview: "", stillPath: nil, airDate: nil, airDateText: nil),
            NextUpEpisode(seasonNumber: 1, episodeNumber: 2, name: "Gran Dillama", overview: "", stillPath: nil, airDate: nil, airDateText: nil),
            NextUpEpisode(seasonNumber: 1, episodeNumber: 3, name: "Llamigos", overview: "", stillPath: nil, airDate: nil, airDateText: nil)
        ]
        let key = TitleIdentity(title: show).key
        let nextUp = NextUpPlanner.nextUp(
            profileState: state,
            episodesBySeries: [key: episodes],
            seriesTitles: [key: show],
            now: now
        )
        XCTAssertEqual(nextUp.count, 1)
        XCTAssertEqual(nextUp[0].lastWatchedEpisodeName, "Gran Dillama")
        XCTAssertNotNil(nextUp[0].lastWatchedAt)

        let plan = TonightThreePlanner.plan(
            TonightThreeInput(
                profileState: state,
                nextUp: nextUp,
                recommendations: [ranked(movie(5, "New One"))],
                now: now
            )
        )
        XCTAssertEqual(plan.initial.map(\.kind), [.nextEpisode, .newToYou])
        XCTAssertEqual(plan.initial[0].heroSentence, "You finished Gran Dillama on Tuesday.")
        XCTAssertEqual(plan.initial[0].episodeName, "Llamigos")
        XCTAssertEqual(plan.initial[0].episodeNumber, 3)
    }

    func testFillsGapsFromRecommenderAndFallsBackToDiscovery() {
        let recA = movie(10, "Rec A")
        let recB = movie(11, "Rec B")
        let recC = movie(12, "Rec C")
        let recD = movie(13, "Rec D")
        let discovery = movie(14, "Discovery E")
        let duplicate = movie(10, "Rec A Duplicate")

        let plan = TonightThreePlanner.plan(
            TonightThreeInput(
                recommendations: [
                    ranked(recA), ranked(recB), ranked(recC), ranked(recD), ranked(duplicate)
                ],
                discovery: [duplicate, discovery]
            )
        )
        XCTAssertEqual(plan.initial.count, 3)
        XCTAssertTrue(plan.initial.allSatisfy { $0.kind == .newToYou })
        XCTAssertEqual(plan.initial.map(\.title.name), ["Rec A", "Rec B", "Rec C"])
        XCTAssertEqual(plan.others.map(\.title.name), ["Rec D", "Discovery E"])
    }

    func testExcludesInProgressLibraryAndNextUpTitlesFromNewPicks() {
        let watched = movie(20, "Watched Movie")
        let libraryTitle = movie(21, "Saved Movie")
        let show = series(22, "Show")
        let candidate = movie(23, "Fresh Pick")
        let state = ProfileState(
            watchProgress: [
                progress(title: watched, position: 30, duration: 100, at: Date())
            ],
            library: [LibraryItem(profileID: profileID, title: libraryTitle)]
        )
        let plan = TonightThreePlanner.plan(
            TonightThreeInput(
                profileState: state,
                resolvedTitles: [watched.id: watched],
                nextUp: [makeNextUp(series: show)],
                recommendations: [
                    ranked(watched), ranked(libraryTitle), ranked(show), ranked(candidate)
                ]
            )
        )
        XCTAssertEqual(plan.initial.map(\.title.name), ["Watched Movie", "Show", "Fresh Pick"])
        XCTAssertTrue(plan.others.isEmpty)
    }

    // MARK: - Show three others

    func testShowThreeOthersNeverRepeatsUntilItRunsOut() {
        let finishTitle = movie(30, "Finish Me")
        let nextShow = series(31, "Next Show")
        let recs = (0..<7).map { movie(40 + $0, "Pick \($0)") }
        let state = ProfileState(
            watchProgress: [
                progress(title: finishTitle, position: 50, duration: 100, at: Date())
            ]
        )
        let plan = TonightThreePlanner.plan(
            TonightThreeInput(
                profileState: state,
                resolvedTitles: [finishTitle.id: finishTitle],
                nextUp: [makeNextUp(series: nextShow)],
                recommendations: recs.enumerated().map { index, title in
                    ranked(title, reason: .becauseYouLiked(seedName: "Seed \(index)"))
                }
            )
        )
        XCTAssertEqual(plan.initial.map(\.title.name), ["Finish Me", "Next Show", "Pick 0"])
        XCTAssertEqual(plan.others.map(\.title.name), ["Pick 1", "Pick 2", "Pick 3", "Pick 4", "Pick 5", "Pick 6"])

        var deck = TonightThreeDeck(plan: plan)
        var seen = Set(deck.current.map(\.id))
        XCTAssertTrue(deck.canShowOthers)

        XCTAssertTrue(deck.showThreeOthers())
        XCTAssertEqual(deck.current.map(\.title.name), ["Pick 1", "Pick 2", "Pick 3"])
        XCTAssertTrue(deck.current.allSatisfy { !seen.contains($0.id) })
        seen.formUnion(deck.current.map(\.id))
        XCTAssertTrue(deck.canShowOthers)

        XCTAssertTrue(deck.showThreeOthers())
        XCTAssertEqual(deck.current.map(\.title.name), ["Pick 4", "Pick 5", "Pick 6"])
        XCTAssertTrue(deck.current.allSatisfy { !seen.contains($0.id) })
        seen.formUnion(deck.current.map(\.id))
        XCTAssertFalse(deck.canShowOthers)
        XCTAssertEqual(seen.count, 9)

        XCTAssertFalse(deck.showThreeOthers())
        XCTAssertEqual(deck.current.map(\.title.name), ["Pick 4", "Pick 5", "Pick 6"])
        XCTAssertEqual(deck.seenIDs.count, 9)
    }

    func testShowThreeOthersShowsRemainderWhenFewerThanThreeLeft() {
        let recs = (0..<5).map { movie(60 + $0, "Only \($0)") }
        let plan = TonightThreePlanner.plan(
            TonightThreeInput(recommendations: recs.map { ranked($0) })
        )
        var deck = TonightThreeDeck(plan: plan)
        XCTAssertEqual(deck.current.map(\.title.name), ["Only 0", "Only 1", "Only 2"])
        XCTAssertTrue(deck.showThreeOthers())
        XCTAssertEqual(deck.current.map(\.title.name), ["Only 3", "Only 4"])
        XCTAssertFalse(deck.canShowOthers)
        XCTAssertFalse(deck.showThreeOthers())
    }

    // MARK: - Offline choice

    private func newPick(_ id: Int) -> TonightPick {
        TonightPick(id: "new:\(id)", kind: .newToYou, title: movie(id, "New \(id)"))
    }

    private func finishPick(_ id: Int) -> TonightPick {
        TonightPick(id: "finish:\(id)", kind: .finish, title: movie(id, "Film \(id)"))
    }

    private func key(_ id: Int) -> String {
        TitleIdentity(title: movie(id, "New \(id)")).key
    }

    func testRefreshKeepsANewPickThatWasAddedToTheLibrary() {
        var deck = TonightThreeDeck(plan: TonightThreePlan(
            initial: [finishPick(1), newPick(2), newPick(3)], others: [newPick(4), newPick(5)]
        ))
        // The planner leaves out Library Titles, so 2 is gone from the new plan.
        deck.refresh(
            with: TonightThreePlan(initial: [finishPick(1), newPick(3), newPick(4)], others: [newPick(5)]),
            finishedKeys: []
        )
        XCTAssertEqual(deck.current.map(\.id), ["finish:1", "new:2", "new:3"])
        XCTAssertEqual(deck.remaining.map(\.id), ["new:4", "new:5"])
    }

    func testRefreshKeepsTheThreeOthersOnScreen() {
        var deck = TonightThreeDeck(plan: TonightThreePlan(
            initial: [finishPick(1), newPick(2), newPick(3)],
            others: [newPick(4), newPick(5), newPick(6), newPick(7)]
        ))
        deck.showThreeOthers()
        deck.refresh(
            with: TonightThreePlan(
                initial: [finishPick(1), newPick(2), newPick(3)],
                others: [newPick(4), newPick(5), newPick(6), newPick(7)]
            ),
            finishedKeys: []
        )
        XCTAssertEqual(deck.current.map(\.id), ["new:4", "new:5", "new:6"])
        XCTAssertEqual(deck.remaining.map(\.id), ["new:7"])
    }

    func testRefreshFollowsWatchProgressAndFillsTheGap() {
        var deck = TonightThreeDeck(plan: TonightThreePlan(
            initial: [finishPick(1), newPick(2), newPick(3)], others: [newPick(4)]
        ))
        // 1 was finished, 2 was started and is what to finish now.
        deck.refresh(
            with: TonightThreePlan(initial: [finishPick(2), newPick(3), newPick(4)], others: []),
            finishedKeys: [key(1), key(2)]
        )
        XCTAssertEqual(deck.current.map(\.id), ["finish:2", "new:3", "new:4"])
        XCTAssertFalse(deck.canShowOthers)
    }

    func testSessionIgnoresHalfLoadedPlansAndStartsOverOnANewDay() {
        let profile = UUID()
        var session = TonightThreeSession()
        func update(_ ids: [Int], day: String = "1", profile id: UUID, complete: Bool = true) {
            session.update(
                plan: TonightThreePlan(initial: ids.map(newPick), others: []),
                finishedKeys: [], profileID: id, day: day, isComplete: complete
            )
        }
        func shown() -> [String] { session.deck?.current.map(\.id) ?? [] }

        update([1], profile: profile, complete: false)
        XCTAssertFalse(session.hasSettledDeck(profileID: profile))
        update([2, 3, 4], profile: profile)
        XCTAssertEqual(shown(), ["new:2", "new:3", "new:4"])

        // Back on Home from another tab, with only a part loaded.
        update([9], profile: profile, complete: false)
        XCTAssertEqual(shown(), ["new:2", "new:3", "new:4"])
        update([5, 6, 7], profile: profile)
        XCTAssertEqual(shown(), ["new:2", "new:3", "new:4"])

        update([5, 6, 7], day: "2", profile: profile)
        XCTAssertEqual(shown(), ["new:5", "new:6", "new:7"])
        session.startOver()
        update([1, 2, 3], day: "2", profile: profile)
        XCTAssertEqual(shown(), ["new:1", "new:2", "new:3"])
        update([4], day: "2", profile: UUID(), complete: false)
        XCTAssertEqual(shown(), ["new:4"])
    }

    func testFirstSentenceDoesNotStopAtAnAbbreviation() {
        XCTAssertEqual(
            TonightPick.firstSentence("Dr. Stone wakes up in a world without people. He starts over."),
            "Dr. Stone wakes up in a world without people."
        )
        XCTAssertEqual(TonightPick.firstSentence("Only one here"), "Only one here")
    }

    func testOfflinePicksFinishNextEpisodeAndNotStartedFromCompletedDownloads() {
        let spring = movie(70, "Spring", genre: "Animation", year: "2019", runtime: 8)
        let caminandes = series(71, "Caminandes")
        let elephants = movie(72, "Elephants Dream", overview: "Two brothers explore.")
        let charge = movie(73, "Charge")

        let downloads = [
            DownloadItem(
                id: "d-spring", titleID: spring.id, displayName: "Spring",
                outputPath: "/tmp/spring.mkv", state: .completed,
                createdAt: Date(timeIntervalSince1970: 300),
                completedAt: Date(timeIntervalSince1970: 400)
            ),
            DownloadItem(
                id: "d-cam", titleID: caminandes.id, episodeID: "\(caminandes.id):s3e3",
                displayName: "Caminandes · S3E3 – Llamigos",
                outputPath: "/tmp/cam.mkv", state: .completed,
                createdAt: Date(timeIntervalSince1970: 350),
                completedAt: Date(timeIntervalSince1970: 500)
            ),
            DownloadItem(
                id: "d-eleph", titleID: elephants.id, displayName: "Elephants Dream",
                outputPath: "/tmp/eleph.mkv", state: .completed,
                createdAt: Date(timeIntervalSince1970: 320),
                completedAt: Date(timeIntervalSince1970: 600)
            ),
            DownloadItem(
                id: "d-charge", titleID: charge.id, displayName: "Charge",
                outputPath: "/tmp/charge.mkv", state: .downloading,
                createdAt: Date(timeIntervalSince1970: 700)
            ),
            DownloadItem(
                id: "d-paused", titleID: "tmdb:74", displayName: "Paused",
                outputPath: "/tmp/paused.mkv", state: .paused,
                createdAt: Date(timeIntervalSince1970: 800)
            )
        ]
        let state = ProfileState(
            watchProgress: [
                progress(title: spring, position: 172.8, duration: 480, at: Date())
            ]
        )
        let input = TonightThreeInput(
            profileState: state,
            resolvedTitles: [
                spring.id: spring,
                caminandes.id: caminandes,
                elephants.id: elephants,
                charge.id: charge
            ],
            nextUp: [makeNextUp(series: caminandes, lastWatchedAt: tuesday())],
            completedDownloads: downloads
        )

        let picks = TonightThreePlanner.offlinePicks(input)
        XCTAssertEqual(picks.count, 3)
        XCTAssertEqual(picks.map(\.kind), [.finish, .nextEpisode, .notStarted])
        XCTAssertEqual(picks.map(\.title.name), ["Spring", "Caminandes", "Elephants Dream"])
        XCTAssertEqual(picks.map(\.downloadID), ["d-spring", "d-cam", "d-eleph"])
        XCTAssertTrue(picks.allSatisfy(\.isOffline))
        XCTAssertEqual(picks[0].heroSubline, "5 of 8 min left")
        XCTAssertEqual(picks[0].progress ?? 0, 0.36, accuracy: 0.001)
        XCTAssertEqual(picks[1].episodeName, "Llamigos")
        XCTAssertEqual(picks[1].heroSentence, "You finished Gran Dillama on Tuesday.")
        XCTAssertEqual(picks[2].heroSentence, "Two brothers explore.")
        XCTAssertFalse(picks.contains { $0.downloadID == "d-charge" || $0.downloadID == "d-paused" })
    }

    func testOfflinePicksWithoutProgressOrNextUpAreAllNotStarted() {
        let elephants = movie(80, "Elephants Dream")
        let downloads = (0..<4).map { index in
            DownloadItem(
                id: "d\(index)",
                titleID: "tmdb:\(90 + index)",
                displayName: "Film \(index)",
                outputPath: "/tmp/\(index).mkv",
                state: .completed,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                completedAt: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        let picks = TonightThreePlanner.offlinePicks(
            TonightThreeInput(
                resolvedTitles: [elephants.id: elephants],
                completedDownloads: downloads
            )
        )
        XCTAssertEqual(picks.count, 3)
        XCTAssertTrue(picks.allSatisfy { $0.kind == .notStarted })
        XCTAssertEqual(picks.map(\.title.name), ["Film 3", "Film 2", "Film 1"])
        XCTAssertEqual(picks[0].heroSubline, "Film")
    }
}
