import Foundation

// MARK: - Pure scoring math

public enum RecommendationMath {
    /// Bayesian-weighted rating: `(v / (v + m)) * R + (m / (v + m)) * C`.
    /// A 10.0 from 3 votes barely moves above the prior mean, while an 8.4
    /// backed by thousands of votes stays high.
    public static func bayesianRating(
        rating: Double?,
        voteCount: Int?,
        config: RecommendationConfiguration = .default
    ) -> Double {
        guard let rating, rating > 0 else { return config.bayesianPriorMean }
        let votes: Double
        if let voteCount {
            votes = Double(max(0, voteCount))
        } else {
            votes = config.unknownVoteCount
        }
        let prior = config.bayesianPriorVotes
        let mean = config.bayesianPriorMean
        return (votes * rating + prior * mean) / (votes + prior)
    }

    /// Maps a Bayesian rating onto [0, 1] for ranking.
    public static func ratingQuality(
        rating: Double?,
        voteCount: Int?,
        config: RecommendationConfiguration = .default
    ) -> Double {
        // Nobody has rated it: usually not out yet or obscure.
        guard let rating, rating > 0 else { return 0.2 }
        let bayesian = bayesianRating(rating: rating, voteCount: voteCount, config: config)
        return clamp((bayesian - 5.0) / 4.0, 0, 1)
    }

    /// Newer releases get a mild boost with a 10-year half-life by default.
    public static func recency(
        releaseYear: Int?,
        now: Date,
        config: RecommendationConfiguration = .default
    ) -> Double {
        guard let releaseYear, releaseYear > 1900 else { return 0 }
        let calendar = StableRandom.utcCalendar
        var components = DateComponents()
        components.year = releaseYear
        components.month = 7
        components.day = 1
        components.timeZone = TimeZone(secondsFromGMT: 0)
        let releaseDate = calendar.date(from: components) ?? now
        let ageYears = max(0, now.timeIntervalSince(releaseDate)) / (365.25 * 86_400)
        guard config.candidateRecencyHalfLifeYears > 0 else { return 0 }
        return pow(0.5, ageYears / config.candidateRecencyHalfLifeYears)
    }

    /// How well a candidate matches the positive and negative parts of the
    /// taste profile. `positive` and `negative` are both in [0, 1].
    public static func featureMatch(
        candidate: TitleTasteFeatures,
        profile: TasteProfile,
        config: RecommendationConfiguration = .default
    ) -> (positive: Double, negative: Double) {
        let genreKeys = uniqueLowercased(candidate.genres)
        let keywordKeys = uniqueLowercased(candidate.keywords.map(\.normalizedName))
        let peopleKeys = uniqueLowercased(candidate.people.map(\.normalizedName))

        let genreAffinities = normalizedAffinities(profile.genreAffinities)
        // Keyword and people keys are already normalized by the builder.
        let keywordAffinities = profile.keywordAffinities
        let peopleAffinities = profile.peopleAffinities

        let genrePos = positiveCosine(keys: genreKeys, affinities: genreAffinities)
        let keywordPos = positiveCosine(keys: keywordKeys, affinities: keywordAffinities)
        let peoplePos = positiveCosine(keys: peopleKeys, affinities: peopleAffinities)

        let language = candidate.originalLanguage?.lowercased()
        let languageValue = language.flatMap { profile.languageAffinities[$0] } ?? 0
        let languagePos = clamp(max(0, languageValue), 0, 1)
        let languageNeg = clamp(max(0, -languageValue), 0, 1)

        let eraValue: Double
        if candidate.releaseYear != nil {
            eraValue = profile.eraAffinities[candidate.eraBucket] ?? 0
        } else {
            eraValue = 0
        }
        let eraPos = clamp(max(0, eraValue), 0, 1)
        let eraNeg = clamp(max(0, -eraValue), 0, 1)

        let kindValue = candidate.kind == .movie ? profile.movieAffinity : profile.seriesAffinity
        let kindPos = clamp(max(0, kindValue), 0, 1)
        let kindNeg = clamp(max(0, -kindValue), 0, 1)

        let positiveWeightSum = max(1e-9,
            config.genreSimilarityWeight + config.keywordSimilarityWeight
                + config.peopleSimilarityWeight + config.languageSimilarityWeight
                + config.eraSimilarityWeight + config.kindSimilarityWeight
        )
        let positive = (
            config.genreSimilarityWeight * genrePos
                + config.keywordSimilarityWeight * keywordPos
                + config.peopleSimilarityWeight * peoplePos
                + config.languageSimilarityWeight * languagePos
                + config.eraSimilarityWeight * eraPos
                + config.kindSimilarityWeight * kindPos
        ) / positiveWeightSum

        let negative = config.genrePenaltyWeight * negativeAverage(keys: genreKeys, affinities: genreAffinities)
            + config.keywordPenaltyWeight * negativeAverage(keys: keywordKeys, affinities: keywordAffinities)
            + config.peoplePenaltyWeight * negativeAverage(keys: peopleKeys, affinities: peopleAffinities)
            + config.languagePenaltyWeight * languageNeg
            + config.eraPenaltyWeight * eraNeg
            + config.kindPenaltyWeight * kindNeg

        return (clamp(positive, 0, 1), clamp(negative, 0, 1))
    }

    /// Normalizes affinity keys to lowercase so canonical genre names such
    /// as "Sci-Fi" match candidate terms lowered for comparison.
    static func normalizedAffinities(_ affinities: [String: Double]) -> [String: Double] {
        var result: [String: Double] = [:]
        for (key, value) in affinities {
            result[key.lowercased(), default: 0] += value
        }
        return result
    }

    /// Cosine-style overlap between a candidate's terms and the positive
    /// profile affinities for one category.
    static func positiveCosine(keys: [String], affinities: [String: Double]) -> Double {
        guard !keys.isEmpty, !affinities.isEmpty else { return 0 }
        var dot = 0.0
        for key in keys {
            if let value = affinities[key], value > 0 {
                dot += value
            }
        }
        guard dot > 0 else { return 0 }
        var normSquared = 0.0
        for value in affinities.values where value > 0 {
            normSquared += value * value
        }
        let denom = sqrt(Double(keys.count)) * sqrt(normSquared)
        guard denom > 0 else { return 0 }
        return clamp(dot / denom, 0, 1)
    }

    /// Average strength of negative affinities among the candidate's terms.
    static func negativeAverage(keys: [String], affinities: [String: Double]) -> Double {
        guard !keys.isEmpty else { return 0 }
        var sum = 0.0
        for key in keys {
            if let value = affinities[key], value < 0 {
                sum += -value
            }
        }
        guard sum > 0 else { return 0 }
        return clamp(sum / Double(keys.count), 0, 1)
    }

    /// Pairwise similarity between two candidates for MMR diversification:
    /// genres, keywords, people, and a franchise signal (shared name prefix
    /// or heavily overlapping lead cast/crew).
    public static func similarity(
        between first: TitleTasteFeatures,
        and second: TitleTasteFeatures
    ) -> Double {
        let genreJ = jaccard(
            Set(first.genres.map { $0.lowercased() }),
            Set(second.genres.map { $0.lowercased() })
        )
        let keywordJ = jaccard(
            Set(first.keywords.map(\.normalizedName)),
            Set(second.keywords.map(\.normalizedName))
        )
        let peopleJ = jaccard(
            Set(first.people.map(\.normalizedName)),
            Set(second.people.map(\.normalizedName))
        )
        let franchise = franchiseSimilarity(first: first, second: second)
        let kindBonus = first.kind == second.kind ? 0.04 : 0
        return clamp(0.58 * genreJ + 0.12 * keywordJ + 0.16 * peopleJ + 0.10 * franchise + kindBonus, 0, 1)
    }

    /// Genres so broad that sharing one says little about a Title.
    private static func genreSpecificity(_ genre: String) -> Double {
        switch genre.lowercased() {
        case "drama": return 0.35
        case "action", "adventure", "comedy", "thriller": return 0.7
        default: return 1
        }
    }

    /// How much a candidate resembles one seed, in [0, 1]: overlapping genres
    /// (broad ones count less), shared cast or directors, and sequels.
    public static func seedSimilarity(
        seed: TitleTasteFeatures,
        candidate: TitleTasteFeatures
    ) -> Double {
        let seedGenres = Set(seed.genres.map { $0.lowercased() })
        let candidateGenres = Set(candidate.genres.map { $0.lowercased() })
        let shared = seedGenres.intersection(candidateGenres).map(genreSpecificity).reduce(0, +)
        let all = seedGenres.union(candidateGenres).map(genreSpecificity).reduce(0, +)
        // A single broad genre in common is not a resemblance.
        let genreScore = shared >= 0.7 && all > 0 ? shared / all : 0

        let sharedPeople = Set(seed.people.map(\.normalizedName))
            .intersection(candidate.people.map(\.normalizedName))
            .count
        let peopleScore = sharedPeople == 0 ? 0 : (sharedPeople == 1 ? 0.25 : 0.5)

        let franchiseScore = isSameFranchise(seed.title.name, candidate.title.name) ? 0.5 : 0
        return clamp(genreScore + peopleScore + franchiseScore, 0, 1)
    }

    /// "Dune" / "Dune: Part Two", but not "Love Actually" / "Love Story".
    static func isSameFranchise(_ first: String, _ second: String) -> Bool {
        func tokens(_ name: String) -> [String] {
            name.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        }
        let left = tokens(first)
        let right = tokens(second)
        let (short, long) = left.count <= right.count ? (left, right) : (right, left)
        guard !short.isEmpty, short.joined().count >= 4 else { return false }
        return Array(long.prefix(short.count)) == short
    }

    static func franchiseSimilarity(first: TitleTasteFeatures, second: TitleTasteFeatures) -> Double {
        let firstTokens = nameTokens(first.title.name)
        let secondTokens = nameTokens(second.title.name)
        if !firstTokens.isEmpty, firstTokens == secondTokens {
            return 1.0
        }
        let firstPeople = Set(first.people.map(\.normalizedName))
        let secondPeople = Set(second.people.map(\.normalizedName))
        if !firstPeople.isEmpty, !secondPeople.isEmpty {
            let overlap = firstPeople.intersection(secondPeople).count
            if overlap >= 2 {
                return 0.9
            }
        }
        if let left = firstTokens.first, let right = secondTokens.first, left == right {
            return 0.75
        }
        return 0
    }

    static func nameTokens(_ name: String) -> [String] {
        let stopWords: Set<String> = ["the", "a", "an", "of", "and", "to", "in", "on"]
        let lowered = name.lowercased()
        let tokens = lowered
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var result: [String] = []
        for token in tokens {
            if result.isEmpty, stopWords.contains(token) { continue }
            result.append(token)
        }
        return Array(result.prefix(2))
    }

    static func jaccard(_ lhs: Set<String>, _ rhs: Set<String>) -> Double {
        if lhs.isEmpty || rhs.isEmpty { return 0 }
        let union = lhs.union(rhs).count
        guard union > 0 else { return 0 }
        return Double(lhs.intersection(rhs).count) / Double(union)
    }

    static func uniqueLowercased(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }
}

// MARK: - Ranked candidate

public struct RankedCandidate: Sendable, Hashable {
    public var candidate: RecommendationCandidate
    public var score: Double
    public var featureSimilarity: Double
    public var negativePenalty: Double
    public var seedAffinity: Double
    public var ratingQuality: Double
    public var recency: Double
    public var seedKey: String?
    public var isExploration: Bool

    public var key: String { candidate.key }

    public var explanation: String {
        String(
            format: "fit=%.3f seed=%.3f rating=%.3f recency=%.3f neg=%.3f -> %.3f",
            featureSimilarity, seedAffinity, ratingQuality, recency, negativePenalty, score
        )
    }
}

// MARK: - Ranker

public enum RecommendationRanker {
    /// Relevance for one candidate. Pure: depends only on the profile, the
    /// injected date, the per-day seed, and configuration.
    public static func relevance(
        candidate: RecommendationCandidate,
        profile: TasteProfile,
        daySeed: UInt64,
        now: Date,
        config: RecommendationConfiguration = .default
    ) -> RankedCandidate {
        let features = candidate.features
        let match = RecommendationMath.featureMatch(candidate: features, profile: profile, config: config)
        let seedAffinity = seedAffinity(for: candidate, profile: profile)
        let quality = RecommendationMath.ratingQuality(
            rating: features.rating,
            voteCount: features.voteCount,
            config: config
        )
        let recency = RecommendationMath.recency(
            releaseYear: features.releaseYear,
            now: now,
            config: config
        )
        return relevance(
            candidate: candidate,
            profile: profile,
            daySeed: daySeed,
            now: now,
            config: config,
            precomputed: (match, seedAffinity, quality, recency)
        )
    }

    private static func relevance(
        candidate: RecommendationCandidate,
        profile: TasteProfile,
        daySeed: UInt64,
        now: Date,
        config: RecommendationConfiguration,
        precomputed: (
            match: (positive: Double, negative: Double),
            seedAffinity: Double,
            quality: Double,
            recency: Double
        )
    ) -> RankedCandidate {
        let isExploration = !candidate.provenance.isEmpty
            && candidate.provenance.allSatisfy { $0.isExploration }
        var score = config.featureWeight * precomputed.match.positive
            + config.seedWeight * precomputed.seedAffinity
            + config.ratingWeight * precomputed.quality
            + config.recencyWeight * precomputed.recency
            - config.negativeWeight * precomputed.match.negative

        if isExploration {
            // Trending is a small exploration share, never the main course.
            score -= (1 - config.explorationMultiplier) * max(0, score)
        }

        // Deterministic per-day jitter: stable within a day, slightly
        // different ordering for near-ties the next day.
        let jitter = deterministicJitter(daySeed: daySeed, key: candidate.key)
        score += config.dailyJitter * jitter

        let chosenSeedKey = bestSeedKey(for: candidate, profile: profile)
        return RankedCandidate(
            candidate: candidate,
            score: score,
            featureSimilarity: precomputed.match.positive,
            negativePenalty: precomputed.match.negative,
            seedAffinity: precomputed.seedAffinity,
            ratingQuality: precomputed.quality,
            recency: precomputed.recency,
            seedKey: chosenSeedKey,
            isExploration: isExploration
        )
    }

    /// Rank + diversify (MMR). Excludes watched, dismissed, disliked, and
    /// in-progress Titles; optionally excludes Library Titles (Top Picks).
    public static func rank(
        candidates: [RecommendationCandidate],
        profile: TasteProfile,
        excluded: RecommendationExclusions,
        excludeLibrary: Bool,
        daySeed: UInt64,
        now: Date,
        limit: Int,
        config: RecommendationConfiguration = .default
    ) -> [RankedCandidate] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var scored: [RankedCandidate] = []
        for candidate in candidates {
            let identity = candidate.identity
            let isExcluded = excludeLibrary
                ? excluded.isExcludedFromTopPicks(identity)
                : excluded.isExcludedFromRecommendations(identity)
            if isExcluded { continue }
            if isUnreleased(candidate.features, now: now) { continue }
            guard seen.insert(candidate.key).inserted else { continue }
            let ranked = relevance(
                candidate: candidate,
                profile: profile,
                daySeed: daySeed,
                now: now,
                config: config
            )
            guard ranked.score > 0 else { continue }
            scored.append(ranked)
        }
        guard !scored.isEmpty else { return [] }
        return diversify(scored: scored, limit: limit, config: config)
    }

    /// MMR diversification over scored candidates: trades a little relevance
    /// for novelty against already-selected items so a shelf is not all one
    /// franchise or genre.
    public static func diversify(
        scored: [RankedCandidate],
        limit: Int,
        config: RecommendationConfiguration = .default
    ) -> [RankedCandidate] {
        guard limit > 0, !scored.isEmpty else { return [] }
        let sorted = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.key < rhs.key
        }
        let maxScore = sorted.first?.score ?? 0
        let scale = max(1e-9, maxScore)

        // Only strong candidates can win a place, so a long tail is not
        // compared pair by pair.
        var pool = Array(sorted.prefix(max(80, limit * 6)))
        var selected: [RankedCandidate] = []
        selected.reserveCapacity(min(limit, pool.count))

        while selected.count < limit, !pool.isEmpty {
            var bestIndex = 0
            var bestMMR = -Double.greatestFiniteMagnitude
            for (index, candidate) in pool.enumerated() {
                let relevanceNorm = max(0, candidate.score) / scale
                var maxSimilarity = 0.0
                for chosen in selected {
                    let similarity = RecommendationMath.similarity(
                        between: candidate.candidate.features,
                        and: chosen.candidate.features
                    )
                    if similarity > maxSimilarity { maxSimilarity = similarity }
                }
                let mmr = config.mmrLambda * relevanceNorm
                    - (1 - config.mmrLambda) * maxSimilarity
                let isBetter: Bool
                if abs(mmr - bestMMR) > 1e-12 {
                    isBetter = mmr > bestMMR
                } else {
                    let best = pool[bestIndex]
                    if candidate.score != best.score {
                        isBetter = candidate.score > best.score
                    } else {
                        isBetter = candidate.key < best.key
                    }
                }
                if isBetter {
                    bestMMR = mmr
                    bestIndex = index
                }
            }
            selected.append(pool.remove(at: bestIndex))
        }
        return selected
    }

    // MARK: - Helpers

    /// Nothing can be streamed before its release date.
    static func isUnreleased(_ features: TitleTasteFeatures, now: Date) -> Bool {
        if let date = LibraryIntelligence.parseDay(features.title.releaseDate) {
            return date > now
        }
        guard let year = features.releaseYear else { return false }
        return year > StableRandom.utcCalendar.component(.year, from: now)
    }

    static func seedAffinity(for candidate: RecommendationCandidate, profile: TasteProfile) -> Double {
        var weights: [String: Double] = [:]
        for seed in profile.seeds {
            weights[seed.key] = seed.normalizedWeight
        }
        var best = 0.0
        for provenance in candidate.provenance {
            guard let seedKey = provenance.seedKey, let seedWeight = weights[seedKey] else { continue }
            let weight = seedWeight * (provenance.strength ?? 1)
            if weight > best { best = weight }
        }
        return best
    }

    static func bestSeedKey(for candidate: RecommendationCandidate, profile: TasteProfile) -> String? {
        var weights: [String: Double] = [:]
        for seed in profile.seeds {
            weights[seed.key] = seed.normalizedWeight
        }
        var chosen: String?
        var best = -Double.greatestFiniteMagnitude
        for provenance in candidate.provenance {
            guard let seedKey = provenance.seedKey, let seedWeight = weights[seedKey] else { continue }
            let weight = seedWeight * (provenance.strength ?? 1)
            if weight > best || (weight == best && (chosen ?? "") > seedKey) {
                best = weight
                chosen = seedKey
            }
        }
        return chosen
    }

    static func deterministicJitter(daySeed: UInt64, key: String) -> Double {
        var generator = StableRandom.Generator(seed: daySeed ^ StableRandom.fnv1a64(key))
        return generator.nextUnit() * 2 - 1
    }
}
