import XCTest
@testable import Vesper

final class LibraryFeatureTests: XCTestCase {
    private let profileID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func movie(
        _ id: Int,
        _ name: String,
        genres: [String] = ["Drama"],
        runtime: Int? = 100,
        rating: Double? = 7.5
    ) -> Title {
        Title(
            tmdbID: id,
            name: name,
            kind: .movie,
            genres: genres,
            runtimeMinutes: runtime,
            rating: rating
        )
    }

    private func item(_ title: Title, daysAgo: Double) -> Vesper.LibraryItem {
        Vesper.LibraryItem(
            profileID: profileID,
            title: title,
            addedAt: now.addingTimeInterval(-daysAgo * 86_400)
        )
    }

    private func ranked(_ id: Int, _ name: String, kind: TitleKind = .movie) -> RankedTitle {
        let title = Title(tmdbID: id, name: name, kind: kind)
        return RankedTitle(
            identity: TitleIdentity(title: title),
            title: title,
            features: TitleTasteFeatures.base(from: title),
            score: 0.8,
            featureSimilarity: 0.5,
            negativePenalty: 0,
            seedAffinity: 0.5,
            ratingQuality: 0.5,
            recency: 0.5,
            reason: .popularPick
        )
    }

    // MARK: - Filters, statuses and sorting words

    func testLibraryFilterWordsMatchTheBoard() {
        XCTAssertEqual(LibraryFilter.allCases.map(\.title), ["All", "Films", "Series", "Videos"])
        XCTAssertEqual(LibraryStatusFilter.allCases.map(\.title), [
            "Any status", "Watching", "Not started", "Watched"
        ])
        XCTAssertEqual(LibrarySort.recentlyAdded.title, "Recently added")
        XCTAssertEqual(LibrarySort.bestMatch.title, "Best match for you")
        XCTAssertEqual(LibrarySort.recentlyAdded.shortTitle, "Recently added")
    }

    // MARK: - Poster status line

    func testPosterStatusLabels() {
        let partialMovie = movie(1, "Spring", runtime: 8)
        let watchedMovie = movie(2, "Sprite Fright", runtime: 10)
        let freshMovie = movie(3, "Charge", runtime: 4)
        let seriesTitle = Title(tmdbID: 4, name: "Caminandes", kind: .series, genres: ["Comedy"])
        let partialSeries = Title(tmdbID: 5, name: "Spring Series", kind: .series, runtimeMinutes: 6)
        let state = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: partialMovie.id),
                    positionSeconds: 36,
                    durationSeconds: 100
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: watchedMovie.id),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .episode(titleID: seriesTitle.id, seasonNumber: 1, episodeNumber: 1),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .episode(titleID: seriesTitle.id, seasonNumber: 1, episodeNumber: 2),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .episode(titleID: partialSeries.id, seasonNumber: 1, episodeNumber: 1),
                    positionSeconds: 40,
                    durationSeconds: 100
                )
            ],
            library: [
                item(partialMovie, daysAgo: 1),
                item(watchedMovie, daysAgo: 2),
                item(freshMovie, daysAgo: 3),
                item(seriesTitle, daysAgo: 4),
                item(partialSeries, daysAgo: 5)
            ]
        )
        let airing = [
            TitleIdentity(title: seriesTitle).key: SeriesAiringInfo(
                airedEpisodeCount: 3,
                totalEpisodeCount: 3,
                fetchedAt: now
            )
        ]
        let context = LibraryIntelligence.Context(profileState: state, airing: airing)
        let summaries = LibraryIntelligence.summaries(items: state.library, context: context, now: now)
        func label(_ id: Int) -> String {
            let summary = summaries.first { $0.item.title.tmdbID == id }!
            return LibraryCardLabel.text(for: summary)
        }
        XCTAssertEqual(label(1), "5 min left")
        XCTAssertEqual(label(2), "Watched")
        XCTAssertEqual(label(3), "Not started")
        XCTAssertEqual(label(4), "2 of 3 watched")
        XCTAssertEqual(label(5), "4 min left")
    }

    // MARK: - Three you saved for later

    func testThreeSavedEachHasATrueReasonAndNoDuplicate() {
        let oldest = movie(1, "Elephants Dream", genres: ["Drama"], runtime: 120)
        let sciFi = movie(2, "Cosmos Laundromat", genres: ["Sci-Fi"], runtime: 100)
        let shortest = movie(3, "Coffee Run", genres: ["Comedy"], runtime: 45)
        let other = movie(4, "Spring", genres: ["Drama"], runtime: 90)
        let newest = movie(5, "Sintel", genres: ["Fantasy"], runtime: 60)
        let finishedSeed = movie(6, "Finished Seed", genres: ["Sci-Fi"], runtime: 30)
        let state = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: finishedSeed.id),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true
                )
            ],
            library: [
                item(oldest, daysAgo: 10),
                item(sciFi, daysAgo: 3),
                item(shortest, daysAgo: 6),
                item(other, daysAgo: 5),
                item(newest, daysAgo: 1)
            ],
            watchedTitles: [finishedSeed]
        )

        let picks = LibraryThreePlanner.plan(state: state)
        XCTAssertEqual(picks.count, 3)
        XCTAssertEqual(picks[0].title.name, "Elephants Dream")
        XCTAssertEqual(picks[0].reason, LibraryThreePick.Reason.savedLongest)
        XCTAssertEqual(picks[1].title.name, "Cosmos Laundromat")
        XCTAssertEqual(picks[1].reason, LibraryThreePick.Reason.mostLikeWhatYouFinish)
        XCTAssertEqual(picks[2].title.name, "Coffee Run")
        XCTAssertEqual(picks[2].reason, LibraryThreePick.Reason.shortest)
        XCTAssertEqual(Set(picks.map(\.identityKey)).count, 3)

        // Every reason is true against the Library.
        let libraryItems = state.library
        let savedLongest = libraryItems.min { $0.addedAt < $1.addedAt }!
        XCTAssertEqual(savedLongest.title.name, picks[0].title.name)
        let shortestRuntime = libraryItems
            .filter { $0.title.id != savedLongest.title.id && $0.title.id != sciFi.id }
            .compactMap { $0.title.runtimeMinutes }
            .min()
        XCTAssertEqual(shortestRuntime, picks[2].title.runtimeMinutes)
    }

    func testThreeSavedFallsBackToNewestWithoutFinishedHistoryOrRuntimes() {
        let first = movie(10, "First", genres: ["Drama"], runtime: nil)
        let second = movie(11, "Second", genres: ["Comedy"], runtime: nil)
        let third = movie(12, "Third", genres: ["Action"], runtime: nil)
        let state = ProfileState(
            library: [
                item(first, daysAgo: 5),
                item(second, daysAgo: 1),
                item(third, daysAgo: 3)
            ]
        )
        let picks = LibraryThreePlanner.plan(state: state)
        XCTAssertEqual(picks.map(\.title.name), ["First", "Second", "Third"])
        let reasons: [LibraryThreePick.Reason] = picks.map(\.reason)
        XCTAssertEqual(reasons, [.savedLongest, .justAdded, .justAdded])
        XCTAssertNotEqual(picks[0].identityKey, picks[1].identityKey)
        XCTAssertNotEqual(picks[1].identityKey, picks[2].identityKey)
    }

    func testThreeSavedWithFewerThanThreeTitles() {
        let only = movie(20, "Only One", runtime: 80)
        let state = ProfileState(library: [item(only, daysAgo: 2)])
        let picks = LibraryThreePlanner.plan(state: state)
        XCTAssertEqual(picks.map(\.title.name), ["Only One"])
        let reasons: [LibraryThreePick.Reason] = picks.map(\.reason)
        XCTAssertEqual(reasons, [.savedLongest])
        XCTAssertTrue(LibraryThreePlanner.plan(state: ProfileState()).isEmpty)
    }

    func testThreeSessionKeepsCardsWhenStateChangesAndFillsAfterRemoval() {
        let one = movie(1, "One", runtime: 100)
        let two = movie(2, "Two", runtime: 60)
        let three = movie(3, "Three", runtime: 80)
        let four = movie(4, "Four", runtime: 90)
        let state = ProfileState(library: [
            item(one, daysAgo: 6),
            item(two, daysAgo: 4),
            item(three, daysAgo: 2),
            item(four, daysAgo: 5)
        ])
        var session = LibraryThreeSession()
        let profile = UUID()
        let initial = LibraryThreePlanner.plan(state: state)
        session.update(
            fresh: initial,
            libraryIdentities: Set(state.library.map { TitleIdentity(title: $0.title).key }),
            profileID: profile
        )
        XCTAssertTrue(session.hasSettled(profileID: profile))
        XCTAssertEqual(session.picks.map(\.title.name), ["One", "Two", "Three"])

        // Marking watched / changing progress gives a different plan, but the
        // cards on screen must not move.
        let changed = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: one.id),
                    positionSeconds: 100,
                    durationSeconds: 100,
                    isCompleted: true
                )
            ],
            library: state.library,
            watchedTitles: [one]
        )
        session.update(
            fresh: LibraryThreePlanner.plan(state: changed),
            libraryIdentities: Set(changed.library.map { TitleIdentity(title: $0.title).key }),
            profileID: profile
        )
        XCTAssertEqual(session.picks.map(\.title.name), ["One", "Two", "Three"])

        // Removing "Two" drops only that card and fills its place.
        let removedLibrary = state.library.filter { $0.title.name != "Two" }
        let removedState = ProfileState(library: removedLibrary)
        session.update(
            fresh: LibraryThreePlanner.plan(state: removedState),
            libraryIdentities: Set(removedLibrary.map { TitleIdentity(title: $0.title).key }),
            profileID: profile
        )
        XCTAssertEqual(session.picks.count, 3)
        XCTAssertFalse(session.picks.contains { $0.title.name == "Two" })
        XCTAssertEqual(session.picks[0].title.name, "One")
        XCTAssertEqual(session.picks[1].title.name, "Three")
        XCTAssertEqual(Set(session.picks.map(\.identityKey)).count, 3)

        // Another Profile starts fresh.
        let otherProfile = UUID()
        session.update(
            fresh: LibraryThreePlanner.plan(state: removedState),
            libraryIdentities: Set(removedLibrary.map { TitleIdentity(title: $0.title).key }),
            profileID: otherProfile
        )
        XCTAssertEqual(session.profileID, otherProfile)
    }

    // MARK: - Three to start with

    func testThreeToStartWithSkipsSavedTitles() {
        let saved = movie(1, "Saved")
        let state = ProfileState(library: [item(saved, daysAgo: 1)])
        let pool = [
            ranked(1, "Saved"),
            ranked(2, "Spring"),
            ranked(3, "Sintel"),
            ranked(4, "Coffee Run")
        ]
        let picks = LibraryThreePlanner.threeToStartWith(rankedPool: pool, state: state)
        XCTAssertEqual(picks.map(\.name), ["Spring", "Sintel", "Coffee Run"])

        let cold = LibraryThreePlanner.threeToStartWith(
            rankedPool: [],
            pickerSuggestions: [movie(9, "Cold One"), movie(10, "Cold Two")],
            state: state
        )
        XCTAssertEqual(cold.map(\.name), ["Cold One", "Cold Two"])
    }
}
