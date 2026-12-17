import XCTest
@testable import Vesper

final class RecommendationEngineTests: XCTestCase {
    private let profileID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Helpers

    private func movie(
        _ id: Int,
        _ name: String,
        genres: [String],
        rating: Double? = 8.0,
        releaseDate: String? = "2020-01-01",
        imdbID: String? = nil
    ) -> Title {
        Title(
            tmdbID: id,
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: name,
            kind: .movie,
            releaseDate: releaseDate,
            genres: genres,
            rating: rating
        )
    }

    private func series(
        _ id: Int,
        _ name: String,
        genres: [String],
        rating: Double? = 8.0,
        releaseDate: String? = "2020-01-01",
        imdbID: String? = nil
    ) -> Title {
        Title(
            tmdbID: id,
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: name,
            kind: .series,
            releaseDate: releaseDate,
            genres: genres,
            rating: rating
        )
    }

    private func completedMovieProgress(
        _ title: Title,
        at date: Date
    ) -> WatchProgress {
        WatchProgress(
            profileID: profileID,
            target: .title(titleID: title.id),
            positionSeconds: 100,
            durationSeconds: 100,
            isCompleted: true,
            updatedAt: date
        )
    }

    private func episodeProgress(
        _ title: Title,
        season: Int,
        episode: Int,
        completed: Bool,
        position: TimeInterval = 100,
        duration: TimeInterval = 100,
        at date: Date
    ) -> WatchProgress {
        WatchProgress(
            profileID: profileID,
            target: .episode(titleID: title.id, seasonNumber: season, episodeNumber: episode),
            positionSeconds: position,
            durationSeconds: duration,
            isCompleted: completed,
            updatedAt: date
        )
    }

    private func feature(
        _ title: Title,
        keywords: [TasteTerm] = [],
        people: [TasteTerm] = [],
        language: String? = "en",
        voteCount: Int? = 1000
    ) -> TitleTasteFeatures {
        TitleTasteFeatures(
            title: title,
            genres: title.genres,
            keywords: keywords,
            people: people,
            originalLanguage: language,
            releaseYear: TitleTasteFeatures.year(from: title.releaseDate),
            rating: title.rating,
            voteCount: voteCount
        )
    }

    private func candidate(
        _ title: Title,
        keyword: [TasteTerm] = [],
        people: [TasteTerm] = [],
        language: String? = "en",
        voteCount: Int? = 1000,
        provenance: [CandidateProvenance]
    ) -> RecommendationCandidate {
        RecommendationCandidate(
            features: feature(
                title,
                keywords: keyword,
                people: people,
                language: language,
                voteCount: voteCount
            ),
            provenance: provenance
        )
    }

    // MARK: - Taste weighting & decay

    func testRecencyDecayHalfLifeAndBuilderDecay() {
        XCTAssertEqual(TasteSignalBuilder.decay(ageDays: 0, halfLifeDays: 75), 1, accuracy: 1e-12)
        XCTAssertEqual(TasteSignalBuilder.decay(ageDays: 75, halfLifeDays: 75), 0.5, accuracy: 1e-12)
        XCTAssertEqual(TasteSignalBuilder.decay(ageDays: 150, halfLifeDays: 75), 0.25, accuracy: 1e-12)
        XCTAssertEqual(TasteSignalBuilder.decay(ageDays: -5, halfLifeDays: 75), 1, accuracy: 1e-12)
        XCTAssertEqual(TasteSignalBuilder.decay(ageDays: 30, halfLifeDays: 0), 0, accuracy: 1e-12)

        let recentTitle = movie(1, "Recent", genres: ["Sci-Fi"], rating: 8.0)
        let oldTitle = movie(2, "Old", genres: ["Sci-Fi"], rating: 8.0)
        let oldDate = now.addingTimeInterval(-75 * 86_400)
        let state = ProfileState(
            watchProgress: [
                completedMovieProgress(recentTitle, at: now),
                completedMovieProgress(oldTitle, at: oldDate)
            ]
        )
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        XCTAssertEqual(signals.count, 2)
        XCTAssertTrue(signals.allSatisfy { $0.kind == .completedMovie })
        XCTAssertTrue(signals.allSatisfy { $0.baseWeight == 1.0 })

        let features: [String: TitleTasteFeatures] = [
            TitleIdentity(title: recentTitle).key: feature(recentTitle),
            TitleIdentity(title: oldTitle).key: feature(oldTitle)
        ]
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: features,
            now: now
        )
        XCTAssertEqual(profile.totalPositiveWeight, 1.5, accuracy: 1e-9)
        XCTAssertEqual(profile.seeds.count, 2)
        XCTAssertEqual(profile.seeds[0].title.name, "Recent")
        XCTAssertEqual(profile.seeds[0].decayedWeight, 1.0, accuracy: 1e-9)
        XCTAssertEqual(profile.seeds[1].decayedWeight, 0.5, accuracy: 1e-9)
        // Both same genre, so the normalized affinity is still 1.
        XCTAssertEqual(profile.genreAffinities["Sci-Fi"] ?? 0, 1.0, accuracy: 1e-9)
    }

    func testSignalWeightsForEpisodesLibraryAndExplicitFeedback() {
        let show = series(100, "Show", genres: ["Drama"])
        let otherShow = series(101, "Long Show", genres: ["Drama"])
        let movieTitle = movie(200, "Saved Movie", genres: ["Comedy"])
        let likedTitle = movie(201, "Liked", genres: ["Action"])
        let dislikedTitle = movie(202, "Disliked", genres: ["Horror"])
        let markedTitle = movie(203, "Marked", genres: ["War"])

        let state = ProfileState(
            watchProgress: [
                episodeProgress(show, season: 1, episode: 1, completed: true, at: now),
                episodeProgress(show, season: 1, episode: 2, completed: true, at: now),
                episodeProgress(otherShow, season: 1, episode: 1, completed: true, at: now),
                episodeProgress(otherShow, season: 1, episode: 2, completed: true, at: now),
                episodeProgress(otherShow, season: 1, episode: 3, completed: true, at: now),
                episodeProgress(otherShow, season: 1, episode: 4, completed: true, at: now)
            ],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: movieTitle, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: show, addedAt: now)
            ],
            recommendations: ProfileRecommendationState(
                feedback: [
                    RecommendationFeedback(kind: .liked, title: likedTitle, updatedAt: now),
                    RecommendationFeedback(kind: .disliked, title: dislikedTitle, updatedAt: now),
                    RecommendationFeedback(kind: .watched, title: markedTitle, updatedAt: now)
                ]
            )
        )

        let signals = TasteSignalBuilder.signals(from: state, now: now)
        func signal(_ kind: SignalKind, identity: TitleIdentity) -> TasteSignal? {
            signals.first { $0.kind == kind && $0.identity.key == identity.key }
        }

        XCTAssertEqual(
            signal(.seriesEpisodes, identity: TitleIdentity(title: show))?.baseWeight ?? 0,
            0.45 + 0.30 * 2,
            accuracy: 1e-9
        )
        // Series weight is capped.
        XCTAssertEqual(
            signal(.seriesEpisodes, identity: TitleIdentity(title: otherShow))?.baseWeight ?? 0,
            1.65,
            accuracy: 1e-9
        )
        // Library-only weight, and a smaller bonus when also watched.
        XCTAssertEqual(
            signal(.library, identity: TitleIdentity(title: movieTitle))?.baseWeight ?? 0,
            0.50,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            signal(.library, identity: TitleIdentity(title: show))?.baseWeight ?? 0,
            0.10,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            signal(.liked, identity: TitleIdentity(title: likedTitle))?.baseWeight ?? 0,
            2.0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            signal(.disliked, identity: TitleIdentity(title: dislikedTitle))?.baseWeight ?? 0,
            -2.5,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            signal(.watchedMarked, identity: TitleIdentity(title: markedTitle))?.baseWeight ?? 0,
            1.0,
            accuracy: 1e-9
        )
        // Dismissed only excludes; it never creates a taste signal.
        let dismissedState = ProfileState(
            recommendations: ProfileRecommendationState(
                feedback: [RecommendationFeedback(kind: .dismissed, title: dislikedTitle, updatedAt: now)]
            )
        )
        XCTAssertTrue(TasteSignalBuilder.signals(from: dismissedState, now: now).isEmpty)
    }

    func testAbandonedTitleIsWeakNegative() {
        let abandonedTitle = movie(10, "Abandoned", genres: ["Horror"], rating: 7.0)
        let justStartedTitle = movie(11, "Started", genres: ["Comedy"], rating: 7.0)
        let partialTitle = movie(12, "Partial", genres: ["Drama"], rating: 7.0)
        let longAgo = now.addingTimeInterval(-20 * 86_400)

        let state = ProfileState(
            watchProgress: [
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: abandonedTitle.id),
                    positionSeconds: 5,
                    durationSeconds: 100,
                    isCompleted: false,
                    updatedAt: longAgo
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: justStartedTitle.id),
                    positionSeconds: 5,
                    durationSeconds: 100,
                    isCompleted: false,
                    updatedAt: now.addingTimeInterval(-2 * 86_400)
                ),
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: partialTitle.id),
                    positionSeconds: 20,
                    durationSeconds: 100,
                    isCompleted: false,
                    updatedAt: longAgo
                )
            ]
        )
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        let abandoned = signals.first { $0.identity.key == TitleIdentity(title: abandonedTitle).key }
        XCTAssertEqual(abandoned?.kind, .abandoned)
        XCTAssertEqual(abandoned?.baseWeight ?? 0, -0.35, accuracy: 1e-9)

        let started = signals.first { $0.identity.key == TitleIdentity(title: justStartedTitle).key }
        XCTAssertEqual(started?.kind, .partialMovie)
        XCTAssertEqual(started?.baseWeight ?? 0, 0.10 + 0.20 * 0.05, accuracy: 1e-9)

        let partial = signals.first { $0.identity.key == TitleIdentity(title: partialTitle).key }
        XCTAssertEqual(partial?.kind, .partialMovie)
        XCTAssertEqual(partial?.baseWeight ?? 0, 0.30 + 0.55 * 0.20, accuracy: 1e-9)

        let features: [String: TitleTasteFeatures] = [
            TitleIdentity(title: abandonedTitle).key: feature(abandonedTitle),
            TitleIdentity(title: partialTitle).key: feature(partialTitle)
        ]
        let profile = TasteProfileBuilder.build(
            signals: signals.filter {
                $0.identity.key == TitleIdentity(title: abandonedTitle).key
                    || $0.identity.key == TitleIdentity(title: partialTitle).key
            },
            featuresByKey: features,
            now: now
        )
        XCTAssertGreaterThan(profile.totalNegativeWeight, 0)
        XCTAssertLessThan(profile.genreAffinities["Horror"] ?? 0, 0)
        XCTAssertGreaterThan(profile.genreAffinities["Drama"] ?? 0, 0)

        let horrorCandidate = movie(20, "Horror Candidate", genres: ["Horror"], rating: 8.4)
        let dramaCandidate = movie(21, "Drama Candidate", genres: ["Drama"], rating: 8.4)
        let horrorMatch = RecommendationMath.featureMatch(
            candidate: feature(horrorCandidate),
            profile: profile
        )
        let dramaMatch = RecommendationMath.featureMatch(
            candidate: feature(dramaCandidate),
            profile: profile
        )
        XCTAssertGreaterThan(horrorMatch.negative, 0)
        XCTAssertEqual(dramaMatch.negative, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(dramaMatch.positive, horrorMatch.positive)
    }

    // MARK: - Exclusions & identity

    func testExclusionsWatchedDismissedInProgressAndLibrary() {
        let watchedMovie = movie(1, "Watched", genres: ["Drama"], imdbID: "tt0000001")
        let inProgressMovie = movie(2, "In Progress", genres: ["Drama"], imdbID: "tt0000002")
        let libraryMovie = movie(3, "Library", genres: ["Comedy"], imdbID: "tt0000003")
        let dismissed = movie(4, "Dismissed", genres: ["Action"], imdbID: "tt0000004")
        let disliked = movie(5, "Disliked", genres: ["Horror"], imdbID: "tt0000005")
        let liked = movie(6, "Liked", genres: ["Romance"], imdbID: "tt0000006")

        let state = ProfileState(
            watchProgress: [
                completedMovieProgress(watchedMovie, at: now),
                WatchProgress(
                    profileID: profileID,
                    target: .title(titleID: inProgressMovie.id),
                    positionSeconds: 50,
                    durationSeconds: 100,
                    isCompleted: false,
                    updatedAt: now
                )
            ],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: watchedMovie, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: libraryMovie, addedAt: now)
            ],
            recommendations: ProfileRecommendationState(
                feedback: [
                    RecommendationFeedback(kind: .dismissed, title: dismissed, updatedAt: now),
                    RecommendationFeedback(kind: .disliked, title: disliked, updatedAt: now),
                    RecommendationFeedback(kind: .liked, title: liked, updatedAt: now)
                ]
            )
        )
        let exclusions = TasteSignalBuilder.exclusions(from: state)
        for title in [watchedMovie, inProgressMovie] {
            let identity = TitleIdentity(title: title)
            XCTAssertTrue(exclusions.isExcludedFromRecommendations(identity), title.name)
            XCTAssertTrue(exclusions.isExcludedFromTopPicks(identity), title.name)
        }
        let dismissedIdentity = TitleIdentity(title: dismissed)
        XCTAssertTrue(exclusions.isExcludedFromRecommendations(dismissedIdentity))
        XCTAssertTrue(exclusions.isExcludedFromTopPicks(dismissedIdentity))
        let dislikedIdentity = TitleIdentity(title: disliked)
        XCTAssertTrue(exclusions.isExcludedFromRecommendations(dislikedIdentity))
        XCTAssertTrue(exclusions.isExcludedFromTopPicks(dislikedIdentity))

        let libraryIdentity = TitleIdentity(title: libraryMovie)
        XCTAssertFalse(exclusions.isExcludedFromRecommendations(libraryIdentity))
        XCTAssertTrue(exclusions.isExcludedFromTopPicks(libraryIdentity))

        let likedIdentity = TitleIdentity(title: liked)
        XCTAssertFalse(exclusions.isExcludedFromRecommendations(likedIdentity))
        XCTAssertTrue(exclusions.isExcludedFromTopPicks(likedIdentity))

        // IMDb ID matching excludes the same Title even if the TMDB ID differs
        // (for example a Cinemeta synthetic negative ID vs a TMDB ID).
        let sameIMDb = Title(
            tmdbID: -999,
            externalIDs: ExternalIDs(imdbID: "TT0000001"),
            name: "Cinemeta Copy",
            kind: .movie
        )
        XCTAssertTrue(exclusions.isExcludedFromRecommendations(TitleIdentity(title: sameIMDb)))
    }

    func testMovieAndSeriesWithSameTMDBIDStayDistinct() {
        let movieTitle = movie(550, "Movie 550", genres: ["Drama"])
        let seriesTitle = series(550, "Series 550", genres: ["Sci-Fi"])

        XCTAssertEqual(TitleIdentity(title: movieTitle).key, "movie:550")
        XCTAssertEqual(TitleIdentity(title: seriesTitle).key, "series:550")
        XCTAssertEqual(movieTitle.id, seriesTitle.id, "Title.id remains tmdb:<n> for persisted compatibility")

        let state = ProfileState(
            watchProgress: [
                completedMovieProgress(movieTitle, at: now),
                episodeProgress(seriesTitle, season: 1, episode: 1, completed: true, at: now)
            ],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: movieTitle, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: seriesTitle, addedAt: now)
            ]
        )
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        let progressIdentities = Set(
            signals
                .filter { $0.kind == .completedMovie || $0.kind == .seriesEpisodes }
                .map(\.identity.key)
        )
        XCTAssertEqual(progressIdentities, ["movie:550", "series:550"])

        let features: [String: TitleTasteFeatures] = [
            TitleIdentity(title: movieTitle).key: feature(movieTitle),
            TitleIdentity(title: seriesTitle).key: feature(seriesTitle)
        ]
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: features,
            now: now
        )
        XCTAssertEqual(profile.signalCount, 2)
        XCTAssertEqual(Set(profile.seeds.map(\.key)), ["movie:550", "series:550"])
        XCTAssertGreaterThan(profile.genreAffinities["Drama"] ?? 0, 0)
        XCTAssertGreaterThan(profile.genreAffinities["Sci-Fi"] ?? 0, 0)

        // Ranking keeps both kind-distinct candidates even though Title IDs match.
        let movieCandidate = candidate(
            movie(550, "Candidate Movie", genres: ["Drama"]),
            provenance: [CandidateProvenance(source: .trending)]
        )
        let seriesCandidate = candidate(
            series(550, "Candidate Series", genres: ["Sci-Fi"]),
            provenance: [CandidateProvenance(source: .trending)]
        )
        let ranked = RecommendationRanker.rank(
            candidates: [movieCandidate, seriesCandidate],
            profile: profile,
            excluded: RecommendationExclusions(),
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: now),
            now: now,
            limit: 10
        )
        XCTAssertEqual(Set(ranked.map(\.key)), ["movie:550", "series:550"])

        // Excluding the watched movie must not exclude the series with the same ID.
        let exclusions = TasteSignalBuilder.exclusions(
            from: ProfileState(
                watchProgress: [completedMovieProgress(movieTitle, at: now)]
            )
        )
        XCTAssertTrue(exclusions.isExcludedFromRecommendations(TitleIdentity(title: movieTitle)))
        XCTAssertFalse(exclusions.isExcludedFromRecommendations(TitleIdentity(title: seriesTitle)))
    }

    // MARK: - Rating & similarity math

    func testBayesianRatingPriorWeightsVotes() {
        let config = RecommendationConfiguration.default
        let inflatedLowVote = RecommendationMath.bayesianRating(
            rating: 10.0,
            voteCount: 3,
            config: config
        )
        let wellVoted = RecommendationMath.bayesianRating(
            rating: 8.4,
            voteCount: 5000,
            config: config
        )
        XCTAssertLessThan(inflatedLowVote, wellVoted)
        XCTAssertEqual(inflatedLowVote, (3 * 10.0 + 400 * 6.8) / 403.0, accuracy: 1e-9)
        XCTAssertEqual(
            RecommendationMath.bayesianRating(rating: nil, voteCount: nil, config: config),
            config.bayesianPriorMean,
            accuracy: 1e-9
        )
        XCTAssertGreaterThan(
            RecommendationMath.ratingQuality(rating: 8.4, voteCount: 5000, config: config),
            RecommendationMath.ratingQuality(rating: 10.0, voteCount: 3, config: config)
        )
        // Unknown vote counts use the conservative default count instead of trusting the mean.
        let unknownVotes = RecommendationMath.bayesianRating(rating: 9.5, voteCount: nil, config: config)
        let fewVotes = RecommendationMath.bayesianRating(rating: 9.5, voteCount: 5, config: config)
        XCTAssertGreaterThan(unknownVotes, fewVotes)
    }

    func testFeatureSimilarityAndNegativePenalty() {
        let watched = movie(1, "Seed", genres: ["Sci-Fi", "Thriller"], rating: 8.5)
        let state = ProfileState(
            watchProgress: [completedMovieProgress(watched, at: now)],
            recommendations: ProfileRecommendationState(
                feedback: [
                    RecommendationFeedback(
                        kind: .disliked,
                        title: movie(2, "Disliked Romance", genres: ["Romance"], rating: 6.5),
                        updatedAt: now
                    )
                ]
            )
        )
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        let features: [String: TitleTasteFeatures] = [
            TitleIdentity(title: watched).key: feature(watched),
            "movie:2": feature(movie(2, "Disliked Romance", genres: ["Romance"], rating: 6.5))
        ]
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: features,
            now: now
        )
        let sciFiCandidate = movie(3, "Sci-Fi Candidate", genres: ["Sci-Fi"], rating: 8.0)
        let romanceCandidate = movie(4, "Romance Candidate", genres: ["Romance"], rating: 8.0)
        let sciFiMatch = RecommendationMath.featureMatch(
            candidate: feature(sciFiCandidate),
            profile: profile
        )
        let romanceMatch = RecommendationMath.featureMatch(
            candidate: feature(romanceCandidate),
            profile: profile
        )
        XCTAssertGreaterThan(sciFiMatch.positive, romanceMatch.positive)
        XCTAssertGreaterThan(romanceMatch.negative, sciFiMatch.negative)

        let profileWithSciFiOnly = TasteProfileBuilder.build(
            signals: [TasteSignal(
                identity: TitleIdentity(title: watched),
                kind: .completedMovie,
                baseWeight: 1.0,
                recencyDate: now,
                titleSnapshot: watched
            )],
            featuresByKey: [TitleIdentity(title: watched).key: feature(watched)],
            now: now
        )
        let rankedSciFi = RecommendationRanker.relevance(
            candidate: candidate(sciFiCandidate, provenance: [CandidateProvenance(source: .trending)]),
            profile: profileWithSciFiOnly,
            daySeed: 1,
            now: now
        )
        let rankedRomance = RecommendationRanker.relevance(
            candidate: candidate(romanceCandidate, provenance: [CandidateProvenance(source: .trending)]),
            profile: profileWithSciFiOnly,
            daySeed: 1,
            now: now
        )
        XCTAssertGreaterThan(rankedSciFi.featureSimilarity, rankedRomance.featureSimilarity)
        XCTAssertGreaterThan(rankedSciFi.score, rankedRomance.score)
    }

    func testExplorationCandidatesAreDiscounted() {
        let seed = movie(1, "Seed", genres: ["Sci-Fi"], rating: 8.0)
        let profile = TasteProfileBuilder.build(
            signals: [TasteSignal(
                identity: TitleIdentity(title: seed),
                kind: .completedMovie,
                baseWeight: 1.0,
                recencyDate: now,
                titleSnapshot: seed
            )],
            featuresByKey: [TitleIdentity(title: seed).key: feature(seed)],
            now: now
        )
        let title = movie(2, "Same", genres: ["Sci-Fi"], rating: 8.0)
        let reveal = RecommendationRanker.relevance(
            candidate: candidate(title, provenance: [CandidateProvenance(source: .seedRecommendations, seedKey: TitleIdentity(title: seed).key)]),
            profile: profile,
            daySeed: 7,
            now: now
        )
        let exploration = RecommendationRanker.relevance(
            candidate: candidate(title, provenance: [CandidateProvenance(source: .trending)]),
            profile: profile,
            daySeed: 7,
            now: now
        )
        XCTAssertFalse(reveal.isExploration)
        XCTAssertTrue(exploration.isExploration)
        XCTAssertLessThan(exploration.score, reveal.score)
    }

    // MARK: - Diversification & determinism

    func testDiversificationMMRPrefersVariety() {
        let config = RecommendationConfiguration.default
        let dune = movie(1, "Dune", genres: ["Sci-Fi"])
        let duneTwo = movie(2, "Dune Part Two", genres: ["Sci-Fi"])
        let duneThree = movie(3, "Dune Messiah", genres: ["Sci-Fi"])
        let duneFour = movie(4, "Dune Prophecy", genres: ["Sci-Fi"])
        let comedy = movie(5, "Comedy Pick", genres: ["Comedy"])

        func ranked(_ title: Title, score: Double) -> RankedCandidate {
            RankedCandidate(
                candidate: RecommendationCandidate(
                    features: feature(title, voteCount: 1000),
                    provenance: [CandidateProvenance(source: .seedRecommendations, seedKey: "movie:0")]
                ),
                score: score,
                featureSimilarity: score,
                negativePenalty: 0,
                seedAffinity: 1,
                ratingQuality: score,
                recency: 0,
                seedKey: "movie:0",
                isExploration: false
            )
        }
        let scored = [
            ranked(dune, score: 1.00),
            ranked(duneTwo, score: 0.99),
            ranked(duneThree, score: 0.98),
            ranked(duneFour, score: 0.97),
            ranked(comedy, score: 0.80)
        ]
        let diversified = RecommendationRanker.diversify(
            scored: scored,
            limit: 3,
            config: config
        )
        XCTAssertEqual(diversified.count, 3)
        XCTAssertEqual(diversified[0].key, "movie:1")
        XCTAssertTrue(
            diversified.contains { $0.key == "movie:5" },
            "MMR should pick the different-genre candidate over a fourth same-franchise Title"
        )
    }

    func testDeterministicPerDayOrder() {
        let profileTitle = movie(1, "Seed", genres: ["Sci-Fi"], rating: 8.5)
        let profile = TasteProfileBuilder.build(
            signals: [TasteSignal(
                identity: TitleIdentity(title: profileTitle),
                kind: .completedMovie,
                baseWeight: 1.0,
                recencyDate: now,
                titleSnapshot: profileTitle
            )],
            featuresByKey: [TitleIdentity(title: profileTitle).key: feature(profileTitle)],
            now: now
        )
        let titles = (10..<18).map { index in
            movie(index, "Candidate \(index)", genres: ["Sci-Fi"], rating: 8.0)
        }
        let candidates = titles.map { title in
            RecommendationCandidate(
                features: feature(title, voteCount: 1000),
                provenance: [CandidateProvenance(source: .discoverGenre, term: "Sci-Fi")]
            )
        }
        let dayOne = now
        let dayTwo = now.addingTimeInterval(86_400)
        let profileID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        let firstRun = RecommendationRanker.rank(
            candidates: candidates,
            profile: profile,
            excluded: RecommendationExclusions(),
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: dayOne),
            now: dayOne,
            limit: 8
        ).map(\.key)
        let secondRun = RecommendationRanker.rank(
            candidates: candidates,
            profile: profile,
            excluded: RecommendationExclusions(),
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: dayOne),
            now: dayOne,
            limit: 8
        ).map(\.key)
        XCTAssertEqual(firstRun, secondRun, "Same Profile and UTC day must be stable")

        let nextDaySeed = StableRandom.dailySeed(profileID: profileID, date: dayTwo)
        XCTAssertNotEqual(
            StableRandom.dailySeed(profileID: profileID, date: dayOne),
            nextDaySeed
        )
        let dayTwoRun = RecommendationRanker.rank(
            candidates: candidates,
            profile: profile,
            excluded: RecommendationExclusions(),
            excludeLibrary: false,
            daySeed: nextDaySeed,
            now: dayTwo,
            limit: 8
        ).map(\.key)
        XCTAssertEqual(Set(dayTwoRun), Set(firstRun))
        XCTAssertNotEqual(firstRun, dayTwoRun, "Near-tie order changes with the next UTC day's seed")
        XCTAssertEqual(StableRandom.dayStamp(for: dayOne), "2027-01-15")
    }

    // MARK: - Cold start

    func testColdStartProducesNoEmptyPersonalShelves() {
        let emptyProfile = TasteProfileBuilder.build(
            signals: [],
            featuresByKey: [:],
            now: now
        )
        XCTAssertTrue(emptyProfile.isColdStart)
        XCTAssertEqual(emptyProfile.signalCount, 0)
        XCTAssertTrue(ShelfComposer.compose(ShelfComposer.Input(
            profile: emptyProfile,
            candidates: [],
            profileState: ProfileState(),
            now: now,
            daySeed: 1
        )).isEmpty)

        let watched = movie(1, "Watched", genres: ["Sci-Fi"])
        let state = ProfileState(watchProgress: [completedMovieProgress(watched, at: now)])
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: [TitleIdentity(title: watched).key: feature(watched)],
            now: now
        )
        XCTAssertEqual(profile.signalCount, 1)
        XCTAssertTrue(profile.isColdStart(threshold: 3))
        // One signal still yields something useful when candidates exist...
        let candidateTitles = (10..<15).map { movie($0, "Similar \($0)", genres: ["Sci-Fi"]) }
        let candidates = candidateTitles.map { title in
            RecommendationCandidate(
                features: feature(title),
                provenance: [CandidateProvenance(
                    source: .seedRecommendations,
                    seedKey: TitleIdentity(title: watched).key,
                    seedName: watched.name
                )]
            )
        }
        let shelves = ShelfComposer.compose(ShelfComposer.Input(
            profile: profile,
            candidates: candidates,
            profileState: state,
            now: now,
            daySeed: 5
        ))
        XCTAssertFalse(shelves.isEmpty)
        // ...and with no candidates, no empty shelves are emitted.
        let emptyShelves = ShelfComposer.compose(ShelfComposer.Input(
            profile: profile,
            candidates: [],
            profileState: state,
            now: now,
            daySeed: 5
        ))
        XCTAssertTrue(emptyShelves.isEmpty)
        XCTAssertTrue(emptyShelves.allSatisfy { !$0.items.isEmpty })
    }

    // MARK: - Shelf composition

    func testShelfCompositionHasNoRepeatedTitlesAndHonestReasons() {
        let seedOne = movie(1, "Seed One", genres: ["Sci-Fi", "Thriller"], rating: 8.5)
        let seedTwo = series(2, "Seed Two", genres: ["Crime", "Drama"], rating: 8.7)
        let libraryUnwatched = movie(3, "Saved Unwatched", genres: ["Sci-Fi"], rating: 7.9)
        let libraryWatched = movie(4, "Saved Watched", genres: ["Sci-Fi"], rating: 8.0)

        let state = ProfileState(
            watchProgress: [
                completedMovieProgress(seedOne, at: now),
                completedMovieProgress(libraryWatched, at: now),
                episodeProgress(seedTwo, season: 1, episode: 1, completed: true, at: now)
            ],
            library: [
                Vesper.LibraryItem(profileID: profileID, title: libraryUnwatched, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: libraryWatched, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: seedOne, addedAt: now),
                Vesper.LibraryItem(profileID: profileID, title: seedTwo, addedAt: now)
            ]
        )
        let signals = TasteSignalBuilder.signals(from: state, now: now)
        let featuresByKey: [String: TitleTasteFeatures] = [
            TitleIdentity(title: seedOne).key: feature(seedOne),
            TitleIdentity(title: seedTwo).key: feature(seedTwo),
            TitleIdentity(title: libraryUnwatched).key: feature(libraryUnwatched),
            TitleIdentity(title: libraryWatched).key: feature(libraryWatched)
        ]
        let profile = TasteProfileBuilder.build(
            signals: signals,
            featuresByKey: featuresByKey,
            now: now
        )

        let sciFiCandidates = (10..<17).map { movie($0, "Sci-Fi \($0)", genres: ["Sci-Fi", "Thriller"], rating: 8.0) }
        let crimeCandidates = (20..<27).map { series($0, "Crime \($0)", genres: ["Crime", "Drama"], rating: 8.0) }
        var candidates: [RecommendationCandidate] = []
        for title in sciFiCandidates {
            candidates.append(candidate(
                title,
                provenance: [
                    CandidateProvenance(source: .seedRecommendations, seedKey: TitleIdentity(title: seedOne).key, seedName: seedOne.name),
                    CandidateProvenance(source: .discoverGenre, term: "Sci-Fi")
                ]
            ))
        }
        for title in crimeCandidates {
            candidates.append(candidate(
                title,
                provenance: [
                    CandidateProvenance(source: .seedSimilar, seedKey: TitleIdentity(title: seedTwo).key, seedName: seedTwo.name),
                    CandidateProvenance(source: .discoverGenre, term: "Crime")
                ]
            ))
        }
        // Library Title also appears as a candidate; Top Picks must exclude it.
        candidates.append(candidate(
            libraryUnwatched,
            provenance: [CandidateProvenance(source: .discoverGenre, term: "Sci-Fi")]
        ))

        let shelves = ShelfComposer.compose(ShelfComposer.Input(
            profile: profile,
            candidates: candidates,
            profileState: state,
            libraryFeatures: featuresByKey,
            now: now,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: now)
        ))

        XCTAssertFalse(shelves.isEmpty)
        XCTAssertTrue(shelves.contains { $0.kind == .topPicks })
        XCTAssertTrue(shelves.contains { $0.kind == .fromLibrary })
        let becauseShelves = shelves.filter { $0.kind == .becauseYouWatched }
        XCTAssertFalse(becauseShelves.isEmpty)
        XCTAssertLessThanOrEqual(becauseShelves.count, 3)
        XCTAssertEqual(Set(becauseShelves.compactMap(\.seedKey)).count, becauseShelves.count)
        XCTAssertTrue(becauseShelves.allSatisfy { $0.items.count >= 3 })

        // No Title repeated across any shelves.
        var seen = Set<String>()
        for shelf in shelves {
            XCTAssertFalse(shelf.items.isEmpty, shelf.title)
            for item in shelf.items {
                XCTAssertTrue(seen.insert(item.identity.key).inserted, "\(item.title.name) repeated in \(shelf.title)")
                XCTAssertFalse(item.reasonText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        // Top Picks never contain the Library Title; From Your Library only has unwatched.
        let topPicks = shelves.first { $0.kind == .topPicks }
        XCTAssertFalse(topPicks?.items.contains { $0.title.name == libraryUnwatched.name } ?? true)
        let fromLibrary = shelves.first { $0.kind == .fromLibrary }
        XCTAssertTrue(fromLibrary?.items.contains { $0.title.name == libraryUnwatched.name } ?? false)
        XCTAssertFalse(fromLibrary?.items.contains { $0.title.name == libraryWatched.name } ?? true)
        // One episode in: that Series belongs to Next Up, not to the unwatched shelf.
        XCTAssertFalse(fromLibrary?.items.contains { $0.title.name == seedTwo.name } ?? true)
    }

    func testOneWatchedTitleCannotFillTopPicks() {
        func ranked(_ id: Int, seed: String) -> RankedCandidate {
            let title = movie(id, "Pick \(id)", genres: ["Drama"], rating: 8)
            let pick = candidate(title, provenance: [
                CandidateProvenance(source: .seedSimilar, seedKey: seed, seedName: seed)
            ])
            var result = RecommendationRanker.relevance(
                candidate: pick,
                profile: TasteProfileBuilder.build(signals: [], featuresByKey: [:], now: now),
                daySeed: 1,
                now: now
            )
            result.seedKey = seed
            return result
        }
        let strong = (1...20).map { ranked($0, seed: "a") }
        let weak = (21...30).map { ranked($0, seed: "b") }
        let mixed = ShelfComposer.selectWithExplorationShare(ranked: strong + weak, limit: 12, config: .default)
        XCTAssertEqual(mixed.count, 12)
        XCTAssertEqual(mixed.filter { $0.seedKey == "a" }.count, 6)

        // With nothing else to offer, the shelf is still full.
        let only = ShelfComposer.selectWithExplorationShare(ranked: strong, limit: 12, config: .default)
        XCTAssertEqual(only.count, 12)
    }

    // MARK: - Offline sanity fixture

    func testSciFiWatchersRankSciFiAboveRomanceAndFeedbackChangesOrder() {
        let dune = movie(438631, "Dune", genres: ["Sci-Fi", "Adventure"], rating: 8.0, releaseDate: "2021-10-22")
        let interstellar = movie(157336, "Interstellar", genres: ["Sci-Fi", "Drama"], rating: 8.4, releaseDate: "2014-11-07")
        let severance = series(95396, "Severance", genres: ["Sci-Fi", "Drama"], rating: 8.7, releaseDate: "2022-02-18")

        var state = ProfileState(
            watchProgress: [
                completedMovieProgress(dune, at: now.addingTimeInterval(-10 * 86_400)),
                completedMovieProgress(interstellar, at: now.addingTimeInterval(-25 * 86_400)),
                episodeProgress(severance, season: 1, episode: 1, completed: true, at: now.addingTimeInterval(-5 * 86_400)),
                episodeProgress(severance, season: 1, episode: 2, completed: true, at: now.addingTimeInterval(-4 * 86_400))
            ]
        )
        var featuresByKey: [String: TitleTasteFeatures] = [
            TitleIdentity(title: dune).key: feature(dune),
            TitleIdentity(title: interstellar).key: feature(interstellar),
            TitleIdentity(title: severance).key: feature(severance)
        ]
        let duneTwo = movie(693134, "Dune: Part Two", genres: ["Sci-Fi", "Adventure"], rating: 8.5, releaseDate: "2024-03-01")
        let arrival = movie(329865, "Arrival", genres: ["Sci-Fi", "Drama"], rating: 8.0, releaseDate: "2016-11-11")
        let notebook = movie(11036, "The Notebook", genres: ["Romance", "Drama"], rating: 7.9, releaseDate: "2004-06-25")
        let laLaLand = movie(313369, "La La Land", genres: ["Romance", "Drama", "Music"], rating: 8.0, releaseDate: "2016-12-09")
        let candidateTitles = [duneTwo, arrival, notebook, laLaLand]
        for title in candidateTitles {
            featuresByKey[TitleIdentity(title: title).key] = feature(title, voteCount: 2000)
        }
        let candidates = candidateTitles.map { title in
            recommendationCandidate(feature(title, voteCount: 2000))
        }

        func profile(for state: ProfileState) -> TasteProfile {
            let signals = TasteSignalBuilder.signals(from: state, now: now)
            return TasteProfileBuilder.build(
                signals: signals,
                featuresByKey: featuresByKey,
                now: now
            )
        }

        var taste = profile(for: state)
        XCTAssertGreaterThan(taste.genreAffinities["Sci-Fi"] ?? 0, 0)
        XCTAssertGreaterThan(
            taste.genreAffinities["Sci-Fi"] ?? 0,
            taste.genreAffinities["Romance"] ?? 0
        )

        var exclusions = TasteSignalBuilder.exclusions(from: state)
        var ranked = RecommendationRanker.rank(
            candidates: candidates,
            profile: taste,
            excluded: exclusions,
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: now),
            now: now,
            limit: 10
        )
        let initialOrder = ranked.map(\.key)
        let laLaInitialScore = ranked.first { $0.key == TitleIdentity(title: laLaLand).key }?.score ?? 0
        let laLaInitialIndex = ranked.firstIndex { $0.key == TitleIdentity(title: laLaLand).key } ?? Int.max
        let sciFiRanks = ranked.filter { $0.candidate.features.genres.contains("Sci-Fi") }.map(\.score)
        let romanceRanks = ranked.filter { $0.candidate.features.genres.contains("Romance") }.map(\.score)
        XCTAssertFalse(sciFiRanks.isEmpty)
        XCTAssertFalse(romanceRanks.isEmpty)
        XCTAssertGreaterThan(
            sciFiRanks.reduce(0, +) / Double(sciFiRanks.count),
            romanceRanks.reduce(0, +) / Double(romanceRanks.count)
        )
        XCTAssertTrue(ranked.first?.candidate.features.genres.contains("Sci-Fi") ?? false)

        // Add explicit "Love it" feedback for a romance Title: the romance
        // candidate should climb relative to the sci-fi candidates and the
        // overall order must change.
        state.recommendations.feedback = [
            RecommendationFeedback(kind: .liked, title: notebook, updatedAt: now)
        ]
        taste = profile(for: state)
        exclusions = TasteSignalBuilder.exclusions(from: state)
        ranked = RecommendationRanker.rank(
            candidates: candidates,
            profile: taste,
            excluded: exclusions,
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: now),
            now: now,
            limit: 10
        )
        let feedbackOrder = ranked.map(\.key)
        XCTAssertNotEqual(initialOrder, feedbackOrder)
        let laLaAfter = ranked.first { $0.key == TitleIdentity(title: laLaLand).key }
        XCTAssertNotNil(laLaAfter)
        XCTAssertGreaterThan(laLaAfter?.score ?? 0, laLaInitialScore)
        _ = laLaInitialIndex

        // "Not for me" on the top sci-fi candidate removes it and changes the
        // top recommendation.
        state.recommendations.feedback = [
            RecommendationFeedback(kind: .disliked, title: duneTwo, updatedAt: now)
        ]
        taste = profile(for: state)
        exclusions = TasteSignalBuilder.exclusions(from: state)
        ranked = RecommendationRanker.rank(
            candidates: candidates,
            profile: taste,
            excluded: exclusions,
            excludeLibrary: false,
            daySeed: StableRandom.dailySeed(profileID: profileID, date: now),
            now: now,
            limit: 10
        )
        XCTAssertFalse(ranked.contains { $0.key == TitleIdentity(title: duneTwo).key })
        XCTAssertNotEqual(ranked.first?.key, initialOrder.first)
    }

    private func recommendationCandidate(_ features: TitleTasteFeatures) -> RecommendationCandidate {
        RecommendationCandidate(
            features: features,
            provenance: [CandidateProvenance(source: .discoverGenre, term: "Drama")]
        )
    }

    // MARK: - Seed similarity

    private func features(
        _ name: String,
        id: Int,
        genres: [String],
        people: [String] = [],
        kind: TitleKind = .movie
    ) -> TitleTasteFeatures {
        TitleTasteFeatures(
            title: Title(tmdbID: id, name: name, kind: kind, releaseDate: "2024", genres: genres, rating: 7.5),
            people: people.map { TasteTerm(name: $0) }
        )
    }

    /// Genres as the live Cinemeta catalogs list them.
    func testSeedSimilarityNeedsMoreThanOneBroadGenre() {
        let dune = features("Dune", id: 1, genres: ["Action", "Adventure", "Drama"], people: ["Denis Villeneuve", "Zendaya"])
        let minimum = RecommendationConfiguration.default.minimumSeedSimilarity
        func similarity(_ other: TitleTasteFeatures) -> Double {
            RecommendationMath.seedSimilarity(seed: dune, candidate: other)
        }
        XCTAssertLessThan(similarity(features("A Dog's Perfect Christmas", id: 2, genres: ["Drama"])), minimum)
        XCTAssertLessThan(similarity(features("It's a Wonderful Life", id: 3, genres: ["Drama", "Family", "Fantasy"])), minimum)
        XCTAssertLessThan(similarity(features("The Invite", id: 4, genres: ["Comedy", "Drama", "Romance"])), minimum)
        XCTAssertLessThan(similarity(features("Elf", id: 5, genres: ["Adventure", "Comedy", "Family"])), minimum)
        let sequel = similarity(features("Dune: Part Two", id: 6, genres: ["Action", "Adventure", "Drama"], people: ["Denis Villeneuve", "Zendaya"]))
        let hungerGames = similarity(features("The Hunger Games", id: 7, genres: ["Action", "Adventure", "Sci-Fi"]))
        XCTAssertGreaterThanOrEqual(hungerGames, minimum)
        XCTAssertGreaterThan(sequel, hungerGames)
        XCTAssertTrue(RecommendationMath.isSameFranchise("Dune", "Dune: Part Two"))
        XCTAssertFalse(RecommendationMath.isSameFranchise("Love Actually", "Love Story"))
        XCTAssertFalse(RecommendationMath.isSameFranchise("It", "It Follows"))
    }

    func testUnreleasedTitlesAreNotRecommended() {
        let seed = Title(tmdbID: 1, name: "Seed", kind: .movie, genres: ["Horror"])
        let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15
        let profile = TasteProfileBuilder.build(
            signals: [TasteSignal(identity: TitleIdentity(title: seed), kind: .liked, baseWeight: 1, recencyDate: now, titleSnapshot: seed)],
            featuresByKey: [:],
            now: now
        )
        let candidates = [("2026-11-01", 10), ("2027-06-01", 11), ("2028", 12), ("2027", 13)].map { date, id in
            RecommendationCandidate(
                features: TitleTasteFeatures(title: Title(tmdbID: id, name: "T\(id)", kind: .movie, releaseDate: date, genres: ["Horror"], rating: 7)),
                provenance: [CandidateProvenance(source: .discoverGenre, term: "Horror")]
            )
        }
        let ranked = RecommendationRanker.rank(
            candidates: candidates, profile: profile, excluded: RecommendationExclusions(),
            excludeLibrary: true, daySeed: 1, now: now, limit: 10
        )
        XCTAssertEqual(Set(ranked.map(\.candidate.features.tmdbID)), [10, 13])
    }

    func testFingerprintIgnoresPlaybackPositionButNotMilestones() {
        let profileID = UUID()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func fingerprint(_ position: Double, after seconds: Double) -> String {
            RecommendationFingerprint.make(profileID: profileID, state: ProfileState(watchProgress: [
                WatchProgress(
                    profileID: profileID, target: .title(titleID: "tmdb:1"),
                    positionSeconds: position, durationSeconds: 6000,
                    updatedAt: start.addingTimeInterval(seconds)
                )
            ]))
        }
        XCTAssertEqual(fingerprint(2000, after: 0), fingerprint(2010, after: 10))
        XCTAssertNotEqual(fingerprint(100, after: 0), fingerprint(2000, after: 10))
        XCTAssertNotEqual(fingerprint(2000, after: 0), fingerprint(5800, after: 10))
    }
}
