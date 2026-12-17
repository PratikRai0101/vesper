import XCTest
@testable import Vesper

final class LibraryIntelligenceTests: XCTestCase {
    private let profileID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func day(_ string: String) -> Date {
        LibraryIntelligence.parseDay(string)!
    }

    private func movie(
        _ id: Int,
        _ name: String,
        genres: [String],
        rating: Double? = 8.0,
        releaseDate: String? = "2020-01-01",
        runtime: Int? = 120
    ) -> Title {
        Title(
            tmdbID: id,
            name: name,
            kind: .movie,
            releaseDate: releaseDate,
            genres: genres,
            runtimeMinutes: runtime,
            rating: rating
        )
    }

    private func series(
        _ id: Int,
        _ name: String,
        genres: [String],
        rating: Double? = 8.0,
        releaseDate: String? = "2020-01-01"
    ) -> Title {
        Title(
            tmdbID: id,
            name: name,
            kind: .series,
            releaseDate: releaseDate,
            genres: genres,
            rating: rating
        )
    }

    private func progress(
        _ title: Title,
        target: WatchTarget? = nil,
        position: TimeInterval,
        duration: TimeInterval = 100,
        completed: Bool = false,
        at date: Date
    ) -> WatchProgress {
        WatchProgress(
            profileID: profileID,
            target: target ?? .title(titleID: title.id),
            positionSeconds: position,
            durationSeconds: duration,
            isCompleted: completed,
            updatedAt: date
        )
    }

    // MARK: - Status

    func testLibraryStatusDerivationForMoviesAndSeries() {
        let watchedMovie = movie(1, "Watched Movie", genres: ["Drama"])
        let watchingMovie = movie(2, "Watching Movie", genres: ["Drama"])
        let notStartedMovie = movie(3, "Not Started Movie", genres: ["Drama"])

        let completeSeries = series(10, "Complete Series", genres: ["Sci-Fi"])
        let watchingSeries = series(11, "Watching Series", genres: ["Sci-Fi"])
        let unknownAiringSeries = series(12, "Unknown Airing", genres: ["Sci-Fi"])
        let partialSeries = series(13, "Partial Series", genres: ["Sci-Fi"])
        let markedSeries = series(14, "Marked Series", genres: ["Sci-Fi"])
        let freshSeries = series(15, "Fresh Series", genres: ["Sci-Fi"])

        let state = ProfileState(
            watchProgress: [
                progress(watchedMovie, position: 100, completed: true, at: now),
                progress(watchingMovie, position: 50, at: now),
                progress(completeSeries, target: .episode(titleID: completeSeries.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now),
                progress(completeSeries, target: .episode(titleID: completeSeries.id, seasonNumber: 1, episodeNumber: 2), position: 100, completed: true, at: now),
                progress(watchingSeries, target: .episode(titleID: watchingSeries.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now),
                progress(unknownAiringSeries, target: .episode(titleID: unknownAiringSeries.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now),
                progress(partialSeries, target: .episode(titleID: partialSeries.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now),
                progress(partialSeries, target: .episode(titleID: partialSeries.id, seasonNumber: 1, episodeNumber: 2), position: 100, completed: true, at: now),
                progress(partialSeries, target: .episode(titleID: partialSeries.id, seasonNumber: 1, episodeNumber: 3), position: 40, at: now),
                progress(markedSeries, target: .episode(titleID: markedSeries.id, seasonNumber: 1, episodeNumber: 1), position: 40, at: now)
            ],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: watchedMovie, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: watchingMovie, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: notStartedMovie, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: completeSeries, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: watchingSeries, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: unknownAiringSeries, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: partialSeries, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: markedSeries, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: freshSeries, addedAt: now)
            ],
            recommendations: ProfileRecommendationState(
                feedback: [RecommendationFeedback(kind: .watched, title: markedSeries, updatedAt: now)]
            )
        )
        let airing: [String: SeriesAiringInfo] = [
            TitleIdentity(title: completeSeries).key: SeriesAiringInfo(airedEpisodeCount: 2, totalEpisodeCount: 2, fetchedAt: now),
            TitleIdentity(title: watchingSeries).key: SeriesAiringInfo(airedEpisodeCount: 3, totalEpisodeCount: 3, fetchedAt: now),
            TitleIdentity(title: partialSeries).key: SeriesAiringInfo(airedEpisodeCount: 2, totalEpisodeCount: 3, fetchedAt: now),
            TitleIdentity(title: freshSeries).key: SeriesAiringInfo(airedEpisodeCount: 4, totalEpisodeCount: 4, fetchedAt: now)
        ]
        let context = LibraryIntelligence.Context(profileState: state, airing: airing)

        XCTAssertEqual(LibraryIntelligence.status(for: watchedMovie, context: context), .watched)
        XCTAssertEqual(LibraryIntelligence.status(for: watchingMovie, context: context), .watching)
        XCTAssertEqual(LibraryIntelligence.status(for: notStartedMovie, context: context), .notStarted)
        XCTAssertEqual(LibraryIntelligence.status(for: completeSeries, context: context), .watched)
        XCTAssertEqual(LibraryIntelligence.status(for: watchingSeries, context: context), .watching)
        // Without airing data a started series cannot be proven complete.
        XCTAssertEqual(LibraryIntelligence.status(for: unknownAiringSeries, context: context), .watching)
        // A partial Episode keeps the series Watching even when all aired Episodes are complete.
        XCTAssertEqual(LibraryIntelligence.status(for: partialSeries, context: context), .watching)
        // Explicit Mark Watched wins.
        XCTAssertEqual(LibraryIntelligence.status(for: markedSeries, context: context), .watched)
        XCTAssertEqual(LibraryIntelligence.status(for: freshSeries, context: context), .notStarted)
    }

    // MARK: - Summary badges

    func testLibrarySummaryBadgesAndProgress() {
        let movieTitle = movie(1, "Partial Movie", genres: ["Drama"])
        let futureMovie = movie(2, "Future Movie", genres: ["Drama"], releaseDate: "2030-05-04")
        let watchingSeries = series(10, "Watching Series", genres: ["Sci-Fi"])
        let freshSeries = series(11, "Fresh Series", genres: ["Sci-Fi"])
        let completeSeries = series(12, "Complete Series", genres: ["Sci-Fi"])
        let finishedMovie = movie(3, "Finished Movie", genres: ["Drama"])

        let state = ProfileState(
            watchProgress: [
                progress(movieTitle, position: 50, at: now),
                progress(finishedMovie, position: 100, completed: true, at: now),
                progress(watchingSeries, target: .episode(titleID: watchingSeries.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now),
                progress(watchingSeries, target: .episode(titleID: watchingSeries.id, seasonNumber: 1, episodeNumber: 2), position: 100, completed: true, at: now),
                progress(completeSeries, target: .episode(titleID: completeSeries.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now),
                progress(completeSeries, target: .episode(titleID: completeSeries.id, seasonNumber: 1, episodeNumber: 2), position: 100, completed: true, at: now)
            ]
        )
        let nextEpisodeDate = day("2027-03-12")
        let airing: [String: SeriesAiringInfo] = [
            TitleIdentity(title: watchingSeries).key: SeriesAiringInfo(
                airedEpisodeCount: 5,
                totalEpisodeCount: 6,
                nextEpisodeSeason: 1,
                nextEpisodeNumber: 6,
                nextEpisodeAirDate: nextEpisodeDate,
                fetchedAt: now
            ),
            TitleIdentity(title: freshSeries).key: SeriesAiringInfo(
                airedEpisodeCount: 4,
                totalEpisodeCount: 4,
                fetchedAt: now
            ),
            TitleIdentity(title: completeSeries).key: SeriesAiringInfo(
                airedEpisodeCount: 2,
                totalEpisodeCount: 2,
                fetchedAt: now
            )
        ]
        let context = LibraryIntelligence.Context(
            profileState: state,
            airing: airing,
            bestMatch: [
                TitleIdentity(title: movieTitle).key: 0.8,
                TitleIdentity(title: futureMovie).key: 0.4
            ]
        )

        let movieSummary = LibraryIntelligence.summary(
            for: Vesper.LibraryItem(profileID: profileID, title: movieTitle, addedAt: now),
            context: context,
            now: now
        )
        XCTAssertEqual(movieSummary.status, .watching)
        XCTAssertEqual(movieSummary.progressFraction ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(movieSummary.bestMatchScore, 0.8, accuracy: 1e-9)

        let futureSummary = LibraryIntelligence.summary(
            for: Vesper.LibraryItem(profileID: profileID, title: futureMovie, addedAt: now),
            context: context,
            now: now
        )
        XCTAssertEqual(futureSummary.status, .notStarted)
        XCTAssertEqual(futureSummary.upcomingText, "Coming May 4")
        XCTAssertNil(futureSummary.progressFraction)

        let watchingSummary = LibraryIntelligence.summary(
            for: Vesper.LibraryItem(profileID: profileID, title: watchingSeries, addedAt: now),
            context: context,
            now: now
        )
        XCTAssertEqual(watchingSummary.status, .watching)
        XCTAssertEqual(watchingSummary.newEpisodeText, "3 left")
        XCTAssertEqual(watchingSummary.upcomingText, "New ep Mar 12")
        XCTAssertEqual(watchingSummary.completedEpisodeCount, 2)
        XCTAssertEqual(watchingSummary.airedEpisodeCount, 5)
        XCTAssertEqual(watchingSummary.progressFraction ?? 0, 2.0 / 5.0, accuracy: 1e-9)

        let freshSummary = LibraryIntelligence.summary(
            for: Vesper.LibraryItem(profileID: profileID, title: freshSeries, addedAt: now),
            context: context,
            now: now
        )
        XCTAssertEqual(freshSummary.status, .notStarted)
        XCTAssertEqual(freshSummary.newEpisodeText, "4 episodes")
        XCTAssertNil(freshSummary.progressFraction)

        let completeSummary = LibraryIntelligence.summary(
            for: Vesper.LibraryItem(profileID: profileID, title: completeSeries, addedAt: now),
            context: context,
            now: now
        )
        XCTAssertEqual(completeSummary.status, .watched)
        XCTAssertNil(completeSummary.newEpisodeText)
        XCTAssertNil(completeSummary.progressFraction)

        let finishedSummary = LibraryIntelligence.summary(
            for: Vesper.LibraryItem(profileID: profileID, title: finishedMovie, addedAt: now),
            context: context,
            now: now
        )
        XCTAssertEqual(finishedSummary.status, .watched)
        XCTAssertNil(finishedSummary.progressFraction)
        XCTAssertNil(finishedSummary.newEpisodeText)
    }

    // MARK: - Filtering & sorting

    func testLibraryFilteringAndSorting() {
        let alpha = movie(1, "Alpha", genres: ["Science Fiction"], rating: 7.0, releaseDate: "2010-01-01", runtime: 150)
        let beta = movie(2, "Beta", genres: ["Drama"], rating: 9.0, releaseDate: "2020-01-01", runtime: 90)
        let gamma = series(3, "Gamma", genres: ["Sci-Fi", "Drama"], rating: 8.0, releaseDate: "2015-01-01")
        let delta = movie(4, "Delta", genres: ["Comedy"], rating: nil, releaseDate: nil, runtime: nil)

        let state = ProfileState(
            watchProgress: [
                progress(alpha, position: 50, at: now.addingTimeInterval(-300)),
                progress(beta, position: 100, completed: true, at: now.addingTimeInterval(-100)),
                progress(gamma, target: .episode(titleID: gamma.id, seasonNumber: 1, episodeNumber: 1), position: 100, completed: true, at: now.addingTimeInterval(-200))
            ],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: alpha, addedAt: now.addingTimeInterval(-400)),
                Vesper.LibraryItem(profileID: profileID, title: beta, addedAt: now.addingTimeInterval(-300)),
                Vesper.LibraryItem(profileID: profileID, title: gamma, addedAt: now.addingTimeInterval(-200)),
                Vesper.LibraryItem(profileID: profileID, title: delta, addedAt: now.addingTimeInterval(-100))
            ]
        )
        let airing: [String: SeriesAiringInfo] = [
            TitleIdentity(title: gamma).key: SeriesAiringInfo(airedEpisodeCount: 1, totalEpisodeCount: 1, fetchedAt: now)
        ]
        let bestMatch: [String: Double] = [
            TitleIdentity(title: alpha).key: 0.9,
            TitleIdentity(title: beta).key: 0.2,
            TitleIdentity(title: gamma).key: 0.6,
            TitleIdentity(title: delta).key: 0.1
        ]
        let context = LibraryIntelligence.Context(profileState: state, airing: airing, bestMatch: bestMatch)
        let summaries = LibraryIntelligence.summaries(items: state.library, context: context, now: now)

        func names(_ result: [LibraryItemSummary]) -> [String] {
            result.map(\.title.name)
        }

        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .movies, status: .all, genre: nil, searchText: "")).sorted(), ["Alpha", "Beta", "Delta"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .series, status: .all, genre: nil, searchText: "")), ["Gamma"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .watching, genre: nil, searchText: "")), ["Alpha"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .watched, genre: nil, searchText: "")).sorted(), ["Beta", "Gamma"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .notStarted, genre: nil, searchText: "")), ["Delta"])
        // Canonical genre matching maps "Science Fiction" to "Sci-Fi".
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .all, genre: "Sci-Fi", searchText: "")).sorted(), ["Alpha", "Gamma"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .all, genre: nil, searchText: "drama")).sorted(), ["Beta", "Gamma"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .all, genre: nil, searchText: "beta")), ["Beta"])
        XCTAssertEqual(names(LibraryIntelligence.filter(summaries: summaries, kind: .all, status: .all, genre: nil, searchText: "2015")), ["Gamma"])

        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .bestMatch)), ["Alpha", "Gamma", "Beta", "Delta"])
        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .recentlyAdded)), ["Delta", "Gamma", "Beta", "Alpha"])
        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .recentlyWatched)), ["Beta", "Gamma", "Alpha", "Delta"])
        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .releaseDate)), ["Beta", "Gamma", "Alpha", "Delta"])
        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .rating)), ["Beta", "Gamma", "Alpha", "Delta"])
        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .titleAZ)), ["Alpha", "Beta", "Delta", "Gamma"])
        XCTAssertEqual(names(LibraryIntelligence.sort(summaries, by: .runtime)), ["Beta", "Alpha", "Delta", "Gamma"])

        XCTAssertEqual(LibraryIntelligence.availableGenres(items: state.library), ["Comedy", "Drama", "Sci-Fi"])
    }

    // MARK: - Surprise Me

    func testSurprisePickIsWeightedDeterministicAndSkipsWatched() {
        let high = movie(1, "High Fit", genres: ["Sci-Fi"])
        let low = movie(2, "Low Fit", genres: ["Romance"])
        let watched = movie(3, "Already Watched", genres: ["Drama"])
        let state = ProfileState(
            watchProgress: [progress(watched, position: 100, completed: true, at: now)],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: high, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: low, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: watched, addedAt: now)
            ]
        )
        let context = LibraryIntelligence.Context(
            profileState: state,
            bestMatch: [
                TitleIdentity(title: high).key: 1.0,
                TitleIdentity(title: low).key: 0.0,
                TitleIdentity(title: watched).key: 1.0
            ]
        )
        let summaries = LibraryIntelligence.summaries(items: state.library, context: context, now: now)

        let first = LibraryIntelligence.surprisePick(summaries: summaries, randomUnit: 0.0)
        XCTAssertEqual(first?.title.name, "High Fit")
        XCTAssertEqual(
            LibraryIntelligence.surprisePick(summaries: summaries, randomUnit: 0.5)?.title.name,
            "High Fit"
        )
        XCTAssertEqual(
            LibraryIntelligence.surprisePick(summaries: summaries, randomUnit: 0.5)?.title.name,
            first?.title.name,
            "Same injected random unit must be deterministic"
        )
        let tail = LibraryIntelligence.surprisePick(summaries: summaries, randomUnit: 0.9999)
        XCTAssertNotNil(tail)
        XCTAssertNotEqual(tail?.title.name, "Already Watched")

        let allWatched = summaries.filter { $0.status == .watched }
        XCTAssertNil(LibraryIntelligence.surprisePick(summaries: allWatched, randomUnit: 0.5))
    }

    // MARK: - Best match & scale

    func testBestMatchScoresUseTasteProfile() {
        let sciFiSeed = movie(1, "Seed", genres: ["Sci-Fi"], rating: 8.5)
        let state = ProfileState(
            watchProgress: [progress(sciFiSeed, position: 100, completed: true, at: now)],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: movie(2, "Sci-Fi Saved", genres: ["Sci-Fi"], rating: 8.0), addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: movie(3, "Romance Saved", genres: ["Romance"], rating: 8.0), addedAt: now)
            ]
        )
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: [TitleIdentity(title: sciFiSeed).key: TitleTasteFeatures(title: sciFiSeed)],
            now: now
        )
        let scores = LibraryIntelligence.bestMatchScores(
            items: state.library,
            profile: profile,
            now: now
        )
        let sciFiScore = scores["movie:2"] ?? 0
        let romanceScore = scores["movie:3"] ?? 0
        XCTAssertGreaterThan(sciFiScore, romanceScore)
    }

    func testSummaryComputationScalesToThousandItems() {
        var items: [Vesper.LibraryItem] = []
        for index in 0..<1000 {
            let kind: TitleKind = index % 2 == 0 ? .movie : .series
            let genres: [String] = index % 3 == 0 ? ["Sci-Fi"] : ["Drama"]
            let releaseDate = "\(2000 + (index % 20))-01-01"
            let runtime = 80 + (index % 60)
            let rating = Double(5 + (index % 5))
            let title = Title(
                tmdbID: index + 1,
                name: "Title \(index)",
                kind: kind,
                releaseDate: releaseDate,
                genres: genres,
                runtimeMinutes: runtime,
                rating: rating
            )
            let addedAt = now.addingTimeInterval(-Double(index) * 60)
            let item = Vesper.LibraryItem(profileID: profileID, title: title, addedAt: addedAt)
            items.append(item)
        }
        let state = ProfileState(library: items)
        let context = LibraryIntelligence.Context(profileState: state)
        let start = CFAbsoluteTimeGetCurrent()
        let summaries = LibraryIntelligence.summaries(items: items, context: context, now: now)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(summaries.count, 1000)
        XCTAssertLessThan(elapsed, 3.0, "Summary computation for 1,000 items should stay fast")

        let filtered = LibraryIntelligence.filter(
            summaries: summaries,
            kind: .series,
            status: .all,
            genre: nil,
            searchText: "Title 1"
        )
        XCTAssertFalse(filtered.isEmpty)
    }
}
