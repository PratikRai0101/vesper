import XCTest
@testable import Vesper

@MainActor
final class SearchFeatureTests: XCTestCase {
    private let profileID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

    private func title(_ id: Int, _ name: String, kind: TitleKind = .movie) -> Title {
        Title(tmdbID: id, name: name, kind: kind)
    }

    private func ranked(_ id: Int, _ name: String, kind: TitleKind = .movie) -> RankedTitle {
        let title = title(id, name, kind: kind)
        return RankedTitle(
            identity: TitleIdentity(title: title),
            title: title,
            features: TitleTasteFeatures.base(from: title),
            score: Double(100 - id),
            featureSimilarity: 0.5,
            negativePenalty: 0,
            seedAffinity: 0.5,
            ratingQuality: 0.5,
            recency: 0.5,
            reason: .popularPick
        )
    }

    // MARK: - Filters

    func testSearchFiltersAreAllFilmsSeriesAndVideos() {
        XCTAssertEqual(SearchFilter.allCases.map(\.title), ["All", "Films", "Series", "Videos"])
        let movie = title(1, "Film", kind: .movie)
        let series = title(2, "Series", kind: .series)
        XCTAssertTrue(SearchFilter.all.matches(movie))
        XCTAssertTrue(SearchFilter.all.matches(series))
        XCTAssertTrue(SearchFilter.films.matches(movie))
        XCTAssertFalse(SearchFilter.films.matches(series))
        XCTAssertTrue(SearchFilter.series.matches(series))
        XCTAssertFalse(SearchFilter.series.matches(movie))
        XCTAssertFalse(SearchFilter.videos.matches(movie))
    }

    // MARK: - Best match first

    func testBestMatchFirstPutsExactThenPrefixThenWordMatchesFirst() {
        let titles = [
            title(1, "A Note About Cosmos"),
            title(2, "Coffee Run"),
            title(3, "Cosmos Laundromat"),
            title(4, "Cosmos")
        ]
        let ordered = SearchRanking.bestMatchFirst(titles, for: "  cosmos ")
        XCTAssertEqual(ordered.map(\.name), [
            "Cosmos",
            "Cosmos Laundromat",
            "A Note About Cosmos",
            "Coffee Run"
        ])
    }

    func testBestMatchFirstIsStableForEqualScores() {
        let titles = [title(1, "Spring Alpha"), title(2, "Spring Beta")]
        let ordered = SearchRanking.bestMatchFirst(titles, for: "spring")
        XCTAssertEqual(ordered.map(\.name), ["Spring Alpha", "Spring Beta"])
    }

    // MARK: - Did you mean

    func testSuggestionComesFromRecentSearchesFirst() {
        let suggestion = SearchSuggestion.suggestion(
            for: "cosmso",
            recentSearches: ["cosmos", "swiss alps"],
            knownTitles: [title(1, "Cosmos Laundromat")]
        )
        XCTAssertEqual(suggestion, "cosmos")
    }

    func testSuggestionFallsBackToKnownTitles() {
        let suggestion = SearchSuggestion.suggestion(
            for: "cosmso",
            recentSearches: [],
            knownTitles: [title(1, "Cosmos Laundromat"), title(2, "Spring")]
        )
        XCTAssertEqual(suggestion, "Cosmos Laundromat")
    }

    func testSuggestionCompletesPrefixAndLeavesOutWhenNothingIsClose() {
        XCTAssertEqual(
            SearchSuggestion.suggestion(
                for: "swiss",
                recentSearches: ["swiss alps"],
                knownTitles: []
            ),
            "swiss alps"
        )
        XCTAssertNil(
            SearchSuggestion.suggestion(
                for: "zzzqqq",
                recentSearches: ["cosmos"],
                knownTitles: [title(1, "Spring")]
            )
        )
        XCTAssertNil(
            SearchSuggestion.suggestion(
                for: "cosmos",
                recentSearches: ["cosmos"],
                knownTitles: [title(1, "Cosmos")]
            )
        )
    }

    // MARK: - Empty states

    func testNothingFoundCopyUsesQueryAndRealSuggestion() {
        let copy = SearchEmptyStateBuilder.copy(
            query: "cosmso",
            filter: .all,
            totalResultCount: 0,
            isOffline: false,
            errorMessage: nil,
            suggestion: "cosmos"
        )
        XCTAssertEqual(copy?.style, .nothingFound)
        XCTAssertEqual(copy?.title, "Nothing called “cosmso”")
        XCTAssertEqual(copy?.suggestion, "cosmos")
        XCTAssertNil(copy?.actionTitle)
    }

    func testNothingFoundLeavesSuggestionOutWhenThereIsNone() {
        let copy = SearchEmptyStateBuilder.copy(
            query: "zzzqqq",
            filter: .all,
            totalResultCount: 0,
            isOffline: false,
            errorMessage: nil,
            suggestion: nil
        )
        XCTAssertEqual(copy?.title, "Nothing called “zzzqqq”")
        XCTAssertNil(copy?.suggestion)
    }

    func testOfflineAndUnreachableAreDifferentFromNothingFound() {
        let offline = SearchEmptyStateBuilder.copy(
            query: "cosmos",
            filter: .all,
            totalResultCount: 0,
            isOffline: true,
            errorMessage: "TMDB search failed",
            suggestion: "cosmos"
        )
        XCTAssertEqual(offline?.style, .unreachable)
        XCTAssertEqual(offline?.title, "No internet")
        XCTAssertNil(offline?.suggestion)
        XCTAssertEqual(offline?.actionTitle, "Try again")

        let unreachable = SearchEmptyStateBuilder.copy(
            query: "cosmos",
            filter: .all,
            totalResultCount: 0,
            isOffline: false,
            errorMessage: "TMDB search failed",
            suggestion: nil
        )
        XCTAssertEqual(unreachable?.style, .unreachable)
        XCTAssertNotEqual(unreachable?.title, "Nothing called “cosmos”")
        XCTAssertEqual(unreachable?.actionTitle, "Try again")
    }

    func testFilterWithNoMatchesOffersAllResults() {
        let copy = SearchEmptyStateBuilder.copy(
            query: "co",
            filter: .series,
            totalResultCount: 2,
            isOffline: false,
            errorMessage: nil,
            suggestion: nil
        )
        XCTAssertEqual(copy?.style, .filtered)
        XCTAssertEqual(copy?.title, "No series called “co”")
        XCTAssertEqual(copy?.actionTitle, "Show all results")
    }

    func testSearchLoaderReportsOfflineFailure() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "key" },
            tmdbSearch: { _ in throw URLError(.notConnectedToInternet) },
            cinemetaSearch: { _ in throw URLError(.notConnectedToInternet) },
            debounceDelay: 0,
            cinemetaDelay: 0.01
        )
        loader.submit("cosmos")
        let deadline = Date().addingTimeInterval(2)
        while loader.isSearching, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(loader.errorMessage)
        XCTAssertTrue(loader.failureIsOffline)
        let copy = SearchEmptyStateBuilder.copy(
            query: "cosmos",
            filter: .all,
            totalResultCount: loader.results.count,
            isOffline: loader.failureIsOffline,
            errorMessage: loader.errorMessage,
            suggestion: nil
        )
        XCTAssertEqual(copy?.style, .unreachable)
    }

    func testTMDBFailureWithEmptyCinemetaAnswerIsUnreachableNotNothingFound() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "key" },
            tmdbSearch: { _ in throw URLError(.cannotConnectToHost) },
            cinemetaSearch: { _ in [] },
            debounceDelay: 0,
            cinemetaDelay: 0.01
        )
        loader.submit("cosmos")
        let deadline = Date().addingTimeInterval(2)
        while loader.isSearching, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(loader.hasCompleted)
        XCTAssertNil(loader.errorMessage)
        XCTAssertTrue(loader.tmdbUnavailable)
        XCTAssertTrue(loader.results.isEmpty)
        let copy = SearchEmptyStateBuilder.copy(
            query: "cosmos",
            filter: .all,
            totalResultCount: 0,
            isOffline: loader.failureIsOffline,
            errorMessage: loader.tmdbUnavailable ? "TMDB did not answer" : nil,
            suggestion: nil
        )
        XCTAssertEqual(copy?.style, .unreachable)
        XCTAssertNotEqual(copy?.title, "Nothing called “cosmos”")
    }

    func testSuccessfulEmptySearchIsNothingFound() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "key" },
            tmdbSearch: { _ in [] },
            cinemetaSearch: { _ in [] },
            debounceDelay: 0,
            cinemetaDelay: 0.01
        )
        loader.submit("zzzqqq")
        let deadline = Date().addingTimeInterval(2)
        while loader.isSearching, Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(loader.hasCompleted)
        XCTAssertFalse(loader.tmdbUnavailable)
        let copy = SearchEmptyStateBuilder.copy(
            query: "zzzqqq",
            filter: .all,
            totalResultCount: 0,
            isOffline: loader.failureIsOffline,
            errorMessage: loader.tmdbUnavailable ? "TMDB did not answer" : nil,
            suggestion: nil
        )
        XCTAssertEqual(copy?.style, .nothingFound)
        XCTAssertEqual(copy?.title, "Nothing called “zzzqqq”")
    }

    // MARK: - Three you haven't seen

    func testThreeYouHaventSeenSkipsLibraryWatchedStartedAndDuplicates() {
        let watched = title(1, "Watched")
        let saved = title(2, "Saved")
        let started = title(3, "Started")
        let state = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: started.id),
                    positionSeconds: 30,
                    durationSeconds: 100
                )
            ],
            library: [LibraryItem(profileID: profileID, title: saved)],
            watchedTitles: [watched]
        )
        let pool = [
            ranked(1, "Watched"),
            ranked(2, "Saved"),
            ranked(3, "Started"),
            ranked(4, "Spring"),
            ranked(4, "Spring"),
            ranked(5, "Sintel"),
            ranked(6, "Coffee Run"),
            ranked(7, "Extra")
        ]
        let picks = SearchThreePlanner.threeYouHaventSeen(from: pool, state: state)
        XCTAssertEqual(picks.map(\.title.name), ["Spring", "Sintel", "Coffee Run"])
        XCTAssertEqual(Set(picks.map(\.identity.key)).count, 3)
    }
}
