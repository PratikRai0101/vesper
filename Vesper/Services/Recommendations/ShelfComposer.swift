import Foundation

/// Pure shelf composition: turns ranked candidates, a taste profile, the
/// Library, and exclusions into the non-empty Home shelves. No I/O and no
/// randomness beyond the injected per-day seed.
public enum ShelfComposer {
    public struct Input: Sendable {
        public var profile: TasteProfile
        public var candidates: [RecommendationCandidate]
        public var profileState: ProfileState
        public var exclusions: RecommendationExclusions
        public var airingByKey: [String: SeriesAiringInfo]
        public var libraryFeatures: [String: TitleTasteFeatures]
        public var now: Date
        public var daySeed: UInt64
        public var config: RecommendationConfiguration

        public init(
            profile: TasteProfile,
            candidates: [RecommendationCandidate],
            profileState: ProfileState,
            exclusions: RecommendationExclusions? = nil,
            airingByKey: [String: SeriesAiringInfo] = [:],
            libraryFeatures: [String: TitleTasteFeatures] = [:],
            now: Date,
            daySeed: UInt64,
            config: RecommendationConfiguration = .default
        ) {
            self.profile = profile
            self.candidates = candidates
            self.profileState = profileState
            self.exclusions = exclusions ?? TasteSignalBuilder.exclusions(from: profileState)
            self.airingByKey = airingByKey
            self.libraryFeatures = libraryFeatures
            self.now = now
            self.daySeed = daySeed
            self.config = config
        }
    }

    public static func compose(_ input: Input) -> [ForYouShelf] {
        let profile = input.profile
        let config = input.config
        let exclusions = input.exclusions
        let now = input.now
        let daySeed = input.daySeed

        // No positive taste at all: show no personal shelves.
        guard profile.totalPositiveWeight > 0, !profile.seeds.isEmpty || !profile.genreAffinities.isEmpty else {
            return []
        }

        var used = TitleIdentitySet()
        // Titles the viewer explicitly liked are already known to them; never
        // recommend them back. Liked seeds still drive their own shelves.
        for feedback in input.profileState.recommendations.feedback where feedback.kind == .liked {
            used.insert(feedback.identity)
        }
        let totalPool = max(1, input.candidates.count)
        let topPickLimit = min(config.shelfLimit, max(3, totalPool / 3))
        let becauseLimit = min(config.shelfLimit, max(3, totalPool / 6))
        let tasteLimit = min(config.shelfLimit, max(3, totalPool / 6))

        // Compute "From Your Library" candidates first and reserve them so
        // recommendation shelves cannot consume them before that shelf.
        let bestMatch = LibraryIntelligence.bestMatchScores(
            items: input.profileState.library,
            profile: profile,
            featuresByKey: input.libraryFeatures,
            now: now,
            config: config
        )
        let libraryContext = LibraryIntelligence.Context(
            profileState: input.profileState,
            airing: input.airingByKey,
            bestMatch: bestMatch
        )
        var libraryPicks: [(item: LibraryItem, features: TitleTasteFeatures, score: Double)] = []
        for item in input.profileState.library {
            let identity = TitleIdentity(title: item.title)
            if used.contains(identity) { continue }
            if exclusions.dismissed.contains(identity) || exclusions.disliked.contains(identity) { continue }
            let status = LibraryIntelligence.status(for: item.title, context: libraryContext)
            // Anything already started belongs to Continue Watching or Next Up.
            guard status != .watched, !exclusions.watchedOrInProgress.contains(identity) else { continue }
            let features = input.libraryFeatures[identity.key] ?? TitleTasteFeatures.base(from: item.title)
            let score = bestMatch[identity.key] ?? 0
            libraryPicks.append((item, features, score))
        }
        libraryPicks.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.item.title.name.localizedCaseInsensitiveCompare(rhs.item.title.name) == .orderedAscending
        }
        libraryPicks = Array(libraryPicks.prefix(config.shelfLimit))
        for entry in libraryPicks {
            used.insert(TitleIdentity(title: entry.item.title))
        }
        var shelves: [ForYouShelf] = []

        // MARK: Top Picks for You
        if !profile.seeds.isEmpty {
            let ranked = RecommendationRanker.rank(
                candidates: input.candidates,
                profile: profile,
                excluded: exclusions,
                excludeLibrary: true,
                daySeed: daySeed,
                now: now,
                limit: max(topPickLimit, config.shelfLimit) * 3,
                config: config
            )
            let picks = selectWithExplorationShare(
                ranked: ranked,
                limit: topPickLimit,
                config: config
            )
            if picks.count >= 3 {
                let items = picks.map { candidate in
                    makeRankedTitle(
                        candidate,
                        reason: topPickReason(for: candidate, profile: profile),
                        sourceSeedKey: candidate.seedKey
                    )
                }
                for item in items { used.insert(item.features) }
                shelves.append(ForYouShelf(
                    id: "topPicks",
                    title: "Top Picks for You",
                    subtitle: "From your Watch Progress, Library, and ratings",
                    kind: .topPicks,
                    items: items
                ))
            }
        }

        // MARK: Because You Watched <Title> (from different seeds)
        var becauseCount = 0
        for seed in profile.seeds {
            guard becauseCount < config.maxBecauseShelves else { break }
            let seedPool = input.candidates.filter { candidate in
                !used.contains(candidate.identity)
                    && candidate.provenance.contains { $0.seedKey == seed.key }
            }
            guard !seedPool.isEmpty else { continue }
            // Rank by closeness to this seed, not to the strongest one.
            var seedProfile = profile
            seedProfile.seeds = [seed]
            let ranked = RecommendationRanker.rank(
                candidates: seedPool,
                profile: seedProfile,
                excluded: exclusions,
                excludeLibrary: false,
                daySeed: daySeed,
                now: now,
                limit: becauseLimit,
                config: config
            )
            let items = ranked.prefix(becauseLimit).map { candidate in
                makeRankedTitle(
                    candidate,
                    reason: seed.seedReason,
                    sourceSeedKey: seed.key
                )
            }
            guard items.count >= 3 else { continue }
            for item in items { used.insert(item.features) }
            becauseCount += 1
            shelves.append(ForYouShelf(
                id: "because:\(seed.key)",
                title: seed.shelfHeading,
                subtitle: nil,
                kind: .becauseYouWatched,
                seedKey: seed.key,
                items: items
            ))
        }

        // MARK: Taste shelves from the top genre combination (1-2 max)
        let topGenres = profile.topGenres(limit: 2)
        if let firstGenre = topGenres.first?.genre {
            let secondGenre = profile.topGenrePair?.second
            var tasteCount = 0

            // Shelf A: "More <Genre> & <Genre> picks" (falls back to the top genre alone).
            let unusedCandidates = input.candidates.filter {
                !exclusions.isExcludedFromRecommendations($0.identity)
                    && !used.contains($0.identity)
            }
            var poolA = unusedCandidates.filter { candidate in
                let genres = Set(candidate.features.genres.map { $0.lowercased() })
                let hasFirst = genres.contains(firstGenre.lowercased())
                if let secondGenre {
                    return hasFirst && genres.contains(secondGenre.lowercased())
                }
                return hasFirst
            }
            if poolA.count < 3, secondGenre != nil {
                poolA = unusedCandidates.filter { candidate in
                    candidate.features.genres.contains { $0.caseInsensitiveCompare(firstGenre) == .orderedSame }
                }
            }
            if poolA.count >= 3, tasteCount < config.maxTasteShelves {
                let ranked = RecommendationRanker.rank(
                    candidates: poolA,
                    profile: profile,
                    excluded: exclusions,
                    excludeLibrary: false,
                    daySeed: daySeed,
                    now: now,
                    limit: tasteLimit,
                    config: config
                ).filter { !used.contains($0.candidate.identity) }
                let chosen = Array(ranked.prefix(tasteLimit))
                if chosen.count >= 3 {
                    let pairReason: RecommendationReason = .moreLikeGenrePair(
                        first: firstGenre,
                        second: chosen.allSatisfy { candidate in
                            guard let secondGenre else { return false }
                            return candidate.candidate.features.genres.contains {
                                $0.caseInsensitiveCompare(secondGenre) == .orderedSame
                            }
                        } ? secondGenre : nil
                    )
                    let items = chosen.map { candidate in
                        makeRankedTitle(
                            candidate,
                            reason: pairReason,
                            sourceSeedKey: candidate.seedKey
                        )
                    }
                    for item in items { used.insert(item.features) }
                    tasteCount += 1
                    let heading: String
                    if case .moreLikeGenrePair(let first, let second) = pairReason, let second, second != first {
                        heading = "More \(first) & \(second) Picks"
                    } else {
                        heading = "More \(firstGenre) Picks"
                    }
                    shelves.append(ForYouShelf(
                        id: "taste:\(firstGenre.lowercased()):pair",
                        title: heading,
                        subtitle: "From your top genres",
                        kind: .taste,
                        items: items
                    ))
                }
            }

            // Shelf B: a second taste shelf from the top genre combination:
            // preferred kind within the top genre, else a top keyword, else
            // the remaining top-genre titles.
            if tasteCount < config.maxTasteShelves {
                let remaining = input.candidates.filter {
                    !exclusions.isExcludedFromRecommendations($0.identity)
                        && !used.contains($0.identity)
                }
                let inFirstGenre = remaining.filter {
                    $0.features.genres.contains { $0.caseInsensitiveCompare(firstGenre) == .orderedSame }
                }
                let preferredKind = profile.preferredKind ?? .movie
                var variantTitle: String?
                var variantReason: RecommendationReason?
                var poolB = inFirstGenre.filter { $0.features.kind == preferredKind }
                if poolB.count >= 3 {
                    variantTitle = "More \(firstGenre) \(preferredKind == .series ? "Series" : "Movies")"
                    variantReason = .moreLikeGenrePair(first: firstGenre, second: nil)
                }
                if poolB.count < 3,
                   let keyword = profile.topKeywords(limit: 1).first,
                   keyword.weight >= 0.4 {
                    let keywordPool = remaining.filter { candidate in
                        candidate.features.keywords.contains { $0.normalizedName == keyword.name }
                    }
                    if keywordPool.count >= 3 {
                        poolB = keywordPool
                        let display = keywordPool
                            .compactMap { candidate in
                                candidate.features.keywords.first { $0.normalizedName == keyword.name }?.name
                            }
                            .first ?? keyword.name.capitalized
                        variantTitle = "More \(display.capitalized) Stories"
                        variantReason = .moreKeyword(keyword: display)
                    }
                }
                if poolB.count < 3, variantTitle == nil {
                    poolB = inFirstGenre
                    variantTitle = "More \(firstGenre) Gems"
                    variantReason = .moreLikeGenrePair(first: firstGenre, second: nil)
                }
                if poolB.count >= 3, let variantTitle, let variantReason {
                    let ranked = RecommendationRanker.rank(
                        candidates: poolB,
                        profile: profile,
                        excluded: exclusions,
                        excludeLibrary: false,
                        daySeed: daySeed,
                        now: now,
                        limit: tasteLimit,
                        config: config
                    ).filter { !used.contains($0.candidate.identity) }
                    let chosen = Array(ranked.prefix(tasteLimit))
                    if chosen.count >= 3 {
                        let items = chosen.map { candidate in
                            makeRankedTitle(
                                candidate,
                                reason: variantReason,
                                sourceSeedKey: candidate.seedKey
                            )
                        }
                        for item in items { used.insert(item.features) }
                        tasteCount += 1
                        shelves.append(ForYouShelf(
                            id: "taste:\(firstGenre.lowercased()):kind",
                            title: variantTitle,
                            subtitle: "More of what you watch",
                            kind: .taste,
                            items: items
                        ))
                    }
                }
            }
        }

        // MARK: From Your Library (unwatched, best fit first)
        if !libraryPicks.isEmpty {
            let items = libraryPicks.map { entry in
                RankedTitle(
                    identity: TitleIdentity(title: entry.item.title),
                    title: entry.item.title,
                    features: entry.features,
                    score: entry.score,
                    featureSimilarity: entry.score,
                    negativePenalty: 0,
                    seedAffinity: 0,
                    ratingQuality: 0,
                    recency: 0,
                    reason: .fromYourLibrary,
                    sourceSeedKey: nil,
                    isExploration: false
                )
            }
            shelves.append(ForYouShelf(
                id: "fromLibrary",
                title: "From Your Library",
                subtitle: "Unwatched Titles that fit your taste",
                kind: .fromLibrary,
                items: items
            ))
        }

        return shelves
    }

    // MARK: - Helpers

    /// Keeps the Top Picks exploration share small but non-zero: at most
    /// `max(1, limit / 6)` trending items, and at least one when any
    /// exploration candidate scored positively. One watched Title fills at most
    /// half of the shelf while picks from other Titles are available.
    static func selectWithExplorationShare(
        ranked: [RankedCandidate],
        limit: Int,
        config: RecommendationConfiguration
    ) -> [RankedCandidate] {
        guard limit > 0 else { return [] }
        let explorationCap = max(1, limit / 6)
        var picks: [RankedCandidate] = []
        var explorationCount = 0
        let seedCap = max(2, limit / 2)
        var seedCounts: [String: Int] = [:]
        var overflow: [RankedCandidate] = []
        for candidate in ranked {
            if picks.count >= limit { break }
            if let seedKey = candidate.seedKey, seedCounts[seedKey, default: 0] >= seedCap {
                overflow.append(candidate)
                continue
            }
            if candidate.isExploration {
                guard explorationCount < explorationCap else { continue }
                explorationCount += 1
            }
            if let seedKey = candidate.seedKey { seedCounts[seedKey, default: 0] += 1 }
            picks.append(candidate)
        }
        for candidate in overflow where picks.count < limit && !candidate.isExploration {
            picks.append(candidate)
        }
        if explorationCount == 0, picks.count >= 4,
           let exploration = ranked.first(where: { $0.isExploration && !picks.contains($0) }) {
            picks[picks.count - 1] = exploration
        }
        return picks
    }

    static func topPickReason(
        for ranked: RankedCandidate,
        profile: TasteProfile
    ) -> RecommendationReason {
        if let seedKey = ranked.seedKey,
           let seed = profile.seeds.first(where: { $0.key == seedKey }),
           seed.normalizedWeight >= 0.30,
           ranked.seedAffinity > 0 {
            return seed.seedReason
        }
        let features = ranked.candidate.features
        let top = profile.topGenres(limit: 2)
        let firstGenre = top.first?.genre
        let secondGenre = profile.topGenrePair?.second
        let genres = Set(features.genres.map { $0.lowercased() })
        if let firstGenre, genres.contains(firstGenre.lowercased()) {
            if let secondGenre, genres.contains(secondGenre.lowercased()) {
                return .moreLikeGenrePair(first: firstGenre, second: secondGenre)
            }
            return .moreLikeGenrePair(first: firstGenre, second: nil)
        }
        if let person = profile.topPeople(limit: 1).first, person.weight >= 0.5,
           features.people.contains(where: { $0.normalizedName == person.name }) {
            let display = features.people.first { $0.normalizedName == person.name }?.name
                ?? person.name.capitalized
            return .moreWithPerson(name: display)
        }
        if let keyword = profile.topKeywords(limit: 1).first, keyword.weight >= 0.5,
           features.keywords.contains(where: { $0.normalizedName == keyword.name }) {
            let display = features.keywords.first { $0.normalizedName == keyword.name }?.name
                ?? keyword.name.capitalized
            return .moreKeyword(keyword: display.capitalized)
        }
        if let genre = features.genres.first(where: { (profile.genreAffinities[$0] ?? 0) >= 0.3 }) {
            return .moreLikeGenrePair(first: genre, second: nil)
        }
        if !ranked.isExploration, let rating = features.rating, rating >= 7.5 {
            return .highlyRated(genre: nil)
        }
        return .popularPick
    }

    static func makeRankedTitle(
        _ candidate: RankedCandidate,
        reason: RecommendationReason,
        sourceSeedKey: String?
    ) -> RankedTitle {
        let features = candidate.candidate.features
        return RankedTitle(
            identity: features.identity,
            title: features.title,
            features: features,
            score: candidate.score,
            featureSimilarity: candidate.featureSimilarity,
            negativePenalty: candidate.negativePenalty,
            seedAffinity: candidate.seedAffinity,
            ratingQuality: candidate.ratingQuality,
            recency: candidate.recency,
            reason: reason,
            sourceSeedKey: sourceSeedKey,
            isExploration: candidate.isExploration
        )
    }
}

/// Used to enforce "no Title repeated between shelves" using both the
/// kind-aware key and IMDb ID.
struct TitleIdentitySet {
    private var keys = Set<String>()
    private var imdbIDs = Set<String>()

    var count: Int { keys.count }

    mutating func insert(_ identity: TitleIdentity) {
        keys.insert(identity.key)
        if let imdb = identity.normalizedIMDbID { imdbIDs.insert(imdb) }
    }

    mutating func insert(_ features: TitleTasteFeatures) {
        insert(features.identity)
    }

    func contains(_ identity: TitleIdentity) -> Bool {
        if keys.contains(identity.key) { return true }
        if let imdb = identity.normalizedIMDbID, imdbIDs.contains(imdb) { return true }
        return false
    }

    func contains(_ features: TitleTasteFeatures) -> Bool {
        contains(features.identity)
    }
}
