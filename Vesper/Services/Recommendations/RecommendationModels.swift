import Foundation

// MARK: - Configuration

/// Tunable constants for the on-device recommendation engine. All scoring is a
/// pure function of local state, resolved taste features, injected date, and
/// a deterministic per-day seed.
public struct RecommendationConfiguration: Codable, Sendable, Hashable {
    // Recency & abandonment
    public var halfLifeDays: Double = 75
    public var abandonedProgressThreshold: Double = 0.15
    public var abandonedIdleDays: Double = 14

    // Cold start
    public var coldStartSignalThreshold: Int = 3

    // Caches
    public var featureCacheTTL: TimeInterval = 14 * 24 * 3600
    public var airingCacheTTL: TimeInterval = 6 * 3600

    // Candidate budgets
    public var maxSeeds: Int = 4
    public var maxBecauseShelves: Int = 3
    public var maxTasteShelves: Int = 2
    public var shelfLimit: Int = 12
    public var maxRequestsInFlight: Int = 4
    /// New Titles looked up per refresh; the rest use local metadata until a
    /// later refresh, so a large Library cannot delay the shelves.
    public var maxFeatureLookupsPerRefresh: Int = 60
    /// After TMDB proves unreachable, go straight to Cinemeta for this long.
    public var tmdbUnreachableCooldown: TimeInterval = 120
    /// Cinemeta has no "similar Titles" endpoint, so a candidate must
    /// resemble a seed at least this much to be attributed to it.
    public var minimumSeedSimilarity: Double = 0.45
    public var tmdbRequestTimeout: TimeInterval = 6
    public var tmdbPhaseTimeout: TimeInterval = 8
    public var candidateFetchTimeout: TimeInterval = 12

    // Signal weights (before recency decay)
    public var completedMovieWeight: Double = 1.0
    public var completedSeriesEpisodeBase: Double = 0.45
    public var completedSeriesEpisodeStep: Double = 0.30
    public var completedSeriesMaxWeight: Double = 1.65
    public var partialMovieBase: Double = 0.30
    public var partialMovieProgress: Double = 0.55
    public var partialSeriesBase: Double = 0.25
    public var partialSeriesProgress: Double = 0.45
    public var justStartedWeight: Double = 0.10
    public var abandonedPenalty: Double = -0.35
    public var libraryOnlyWeight: Double = 0.50
    public var libraryAlsoWatchedBonus: Double = 0.10
    public var likedWeight: Double = 2.0
    public var dislikedWeight: Double = -2.5
    public var watchedMarkedWeight: Double = 1.0

    // Feature similarity weights (positive part; normalized internally)
    public var genreSimilarityWeight: Double = 0.50
    public var keywordSimilarityWeight: Double = 0.16
    public var peopleSimilarityWeight: Double = 0.16
    public var languageSimilarityWeight: Double = 0.05
    public var eraSimilarityWeight: Double = 0.05
    public var kindSimilarityWeight: Double = 0.08

    // Negative affinity penalties (subtracted from similarity)
    public var genrePenaltyWeight: Double = 0.30
    public var keywordPenaltyWeight: Double = 0.15
    public var peoplePenaltyWeight: Double = 0.15
    public var languagePenaltyWeight: Double = 0.05
    public var eraPenaltyWeight: Double = 0.04
    public var kindPenaltyWeight: Double = 0.10

    // Relevance combination
    public var featureWeight: Double = 0.60
    public var seedWeight: Double = 0.30
    public var ratingWeight: Double = 0.20
    public var recencyWeight: Double = 0.08
    public var negativeWeight: Double = 0.35
    public var explorationMultiplier: Double = 0.55
    public var dailyJitter: Double = 0.02

    // Bayesian rating prior
    public var bayesianPriorMean: Double = 6.8
    public var bayesianPriorVotes: Double = 400
    public var unknownVoteCount: Double = 300

    // Diversification
    public var mmrLambda: Double = 0.72
    public var candidateRecencyHalfLifeYears: Double = 10

    public init() {}

    public static let `default` = RecommendationConfiguration()
}

// MARK: - Taste features

/// A keyword or person name with its TMDB ID when known.
public struct TasteTerm: Codable, Sendable, Hashable {
    public var id: Int?
    public var name: String

    public init(id: Int? = nil, name: String) {
        self.id = id
        self.name = name
    }

    public var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// The taste-bearing feature vector extracted for one Title.
public struct TitleTasteFeatures: Codable, Sendable, Hashable {
    public var kind: TitleKind
    public var tmdbID: Int
    public var imdbID: String?
    public var title: Title
    /// Canonical genre names (see `GenreVocabulary`).
    public var genres: [String]
    public var keywords: [TasteTerm]
    /// Directors / series creators and top-billed cast.
    public var people: [TasteTerm]
    public var originalLanguage: String?
    public var releaseYear: Int?
    public var rating: Double?
    public var voteCount: Int?
    public var popularity: Double?
    public var runtimeMinutes: Int?

    public var identity: TitleIdentity {
        TitleIdentity(kind: kind, tmdbID: tmdbID, imdbID: imdbID)
    }

    public var key: String { identity.key }

    public var eraBucket: String {
        guard let releaseYear else { return TitleTasteFeatures.unknownEra }
        switch releaseYear {
        case ..<1980: return "pre-1980"
        case 1980...1989: return "1980s"
        case 1990...1999: return "1990s"
        case 2000...2009: return "2000s"
        case 2010...2019: return "2010s"
        default: return "2020s"
        }
    }

    public static let unknownEra = "unknown"

    /// Feature vector derived from locally available metadata only (no
    /// network). Used for Library items and as a fallback when neither TMDB
    /// nor Cinemeta can enrich a Title.
    public static func base(from title: Title) -> TitleTasteFeatures {
        TitleTasteFeatures(title: title)
    }

    public init(title: Title) {
        self.kind = title.kind
        self.tmdbID = title.tmdbID
        self.imdbID = title.imdbID
        self.title = title
        self.genres = GenreVocabulary.canonicalGenres(title.genres)
        self.keywords = []
        self.people = []
        self.originalLanguage = nil
        self.releaseYear = TitleTasteFeatures.year(from: title.releaseDate)
        self.rating = title.rating
        self.voteCount = nil
        self.popularity = nil
        self.runtimeMinutes = title.runtimeMinutes
    }

    public init(
        title: Title,
        genres: [String]? = nil,
        keywords: [TasteTerm] = [],
        people: [TasteTerm] = [],
        originalLanguage: String? = nil,
        releaseYear: Int? = nil,
        rating: Double? = nil,
        voteCount: Int? = nil,
        popularity: Double? = nil
    ) {
        self.kind = title.kind
        self.tmdbID = title.tmdbID
        self.imdbID = title.imdbID
        self.title = title
        self.genres = GenreVocabulary.canonicalGenres(genres ?? title.genres)
        self.keywords = keywords
        self.people = people
        self.originalLanguage = originalLanguage?.lowercased()
        self.releaseYear = releaseYear ?? TitleTasteFeatures.year(from: title.releaseDate)
        self.rating = rating ?? title.rating
        self.voteCount = voteCount
        self.popularity = popularity
        self.runtimeMinutes = title.runtimeMinutes
    }

    public static func year(from releaseDate: String?) -> Int? {
        guard let releaseDate else { return nil }
        let trimmed = releaseDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }
        // Handles "2010-07-16" and Cinemeta's "2010" / "2010–2015".
        let prefix = String(trimmed.prefix(4))
        return Int(prefix)
    }
}

// MARK: - Taste profile

/// One positive seed Title (watched, saved, or liked) that can power a
/// "Because You Watched" shelf.
public struct TasteSeed: Codable, Sendable, Hashable {
    public var identity: TitleIdentity
    public var title: Title
    public var decayedWeight: Double
    public var normalizedWeight: Double
    public var primaryGenre: String?
    public var genres: [String]
    public var hasWatchedEvidence: Bool
    public var hasLikedEvidence: Bool
    public var hasLibraryEvidence: Bool

    public var key: String { identity.key }

    /// Honest shelf heading for this seed.
    public var shelfHeading: String {
        if hasWatchedEvidence {
            return "Because you watched \(title.name)"
        }
        if hasLikedEvidence {
            return "Because you liked \(title.name)"
        }
        return "More like \(title.name)"
    }

    /// Short per-title reason when a recommendation is driven by this seed.
    public var reasonText: String {
        seedReason.text
    }

    public var seedReason: RecommendationReason {
        if hasWatchedEvidence {
            return .becauseYouWatched(seedName: title.name)
        }
        if hasLikedEvidence {
            return .becauseYouLiked(seedName: title.name)
        }
        return .moreLike(seedName: title.name)
    }
}

/// Aggregated taste from local signals. Each affinity map is normalized to
/// [-1, 1] by its largest absolute raw weight.
public struct TasteProfile: Codable, Sendable, Hashable {
    public var genreAffinities: [String: Double]
    public var keywordAffinities: [String: Double]
    public var peopleAffinities: [String: Double]
    public var languageAffinities: [String: Double]
    public var eraAffinities: [String: Double]
    public var movieAffinity: Double
    public var seriesAffinity: Double
    public var rawGenreWeights: [String: Double]
    public var seeds: [TasteSeed]
    public var signalCount: Int
    public var totalPositiveWeight: Double
    public var totalNegativeWeight: Double
    public var strongestSignalWeight: Double
    public var positiveMovieWeight: Double
    public var positiveSeriesWeight: Double

    public init(
        genreAffinities: [String: Double] = [:],
        keywordAffinities: [String: Double] = [:],
        peopleAffinities: [String: Double] = [:],
        languageAffinities: [String: Double] = [:],
        eraAffinities: [String: Double] = [:],
        movieAffinity: Double = 0,
        seriesAffinity: Double = 0,
        rawGenreWeights: [String: Double] = [:],
        seeds: [TasteSeed] = [],
        signalCount: Int = 0,
        totalPositiveWeight: Double = 0,
        totalNegativeWeight: Double = 0,
        strongestSignalWeight: Double = 0,
        positiveMovieWeight: Double = 0,
        positiveSeriesWeight: Double = 0
    ) {
        self.genreAffinities = genreAffinities
        self.keywordAffinities = keywordAffinities
        self.peopleAffinities = peopleAffinities
        self.languageAffinities = languageAffinities
        self.eraAffinities = eraAffinities
        self.movieAffinity = movieAffinity
        self.seriesAffinity = seriesAffinity
        self.rawGenreWeights = rawGenreWeights
        self.seeds = seeds
        self.signalCount = signalCount
        self.totalPositiveWeight = totalPositiveWeight
        self.totalNegativeWeight = totalNegativeWeight
        self.strongestSignalWeight = strongestSignalWeight
        self.positiveMovieWeight = positiveMovieWeight
        self.positiveSeriesWeight = positiveSeriesWeight
    }

    public static let empty = TasteProfile()

    public var isColdStart: Bool {
        signalCount < RecommendationConfiguration.default.coldStartSignalThreshold
    }

    public func isColdStart(threshold: Int) -> Bool {
        signalCount < threshold
    }

    /// Positive genres ordered by weight (ties broken alphabetically).
    public func topGenres(limit: Int = 3) -> [(genre: String, weight: Double)] {
        Array(GenreVocabulary.sortedByPreference(genreAffinities).prefix(max(0, limit)))
    }

    /// Top genre pair when the second genre is a meaningful part of the
    /// combination (at least 30% of the top genre's weight).
    public var topGenrePair: (first: String, second: String)? {
        let top = topGenres(limit: 2)
        guard top.count == 2, top[0].weight > 0, top[1].weight >= top[0].weight * 0.30 else {
            return nil
        }
        return (top[0].genre, top[1].genre)
    }

    public var preferredKind: TitleKind? {
        if positiveMovieWeight <= 0 && positiveSeriesWeight <= 0 { return nil }
        if positiveSeriesWeight > positiveMovieWeight * 1.15 { return .series }
        if positiveMovieWeight > positiveSeriesWeight * 1.15 { return .movie }
        // Too close to call: follow the strongest single signal's kind.
        return seeds.first?.identity.kind ?? .movie
    }

    public func topKeywords(limit: Int = 2) -> [(name: String, weight: Double)] {
        Self.positiveAffinities(keywordAffinities, limit: limit).map { (name: $0.key, weight: $0.value) }
    }

    public func topPeople(limit: Int = 2) -> [(name: String, weight: Double)] {
        Self.positiveAffinities(peopleAffinities, limit: limit).map { (name: $0.key, weight: $0.value) }
    }

    private static func positiveAffinities(
        _ affinities: [String: Double],
        limit: Int
    ) -> [(key: String, value: Double)] {
        affinities
            .filter { $0.value > 0 }
            .map { (key: $0.key, value: $0.value) }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(max(0, limit))
            .map { $0 }
    }
}

// MARK: - Local signals

public enum SignalKind: String, Codable, Sendable, Hashable {
    case completedMovie
    case partialMovie
    case abandoned
    case seriesEpisodes
    case library
    case liked
    case disliked
    case watchedMarked
}

/// A single decayed-able local signal derived from Watch Progress, Library,
/// or explicit feedback.
public struct TasteSignal: Codable, Sendable, Hashable {
    public var identity: TitleIdentity
    public var kind: SignalKind
    public var baseWeight: Double
    public var recencyDate: Date
    public var titleSnapshot: Title?

    public init(
        identity: TitleIdentity,
        kind: SignalKind,
        baseWeight: Double,
        recencyDate: Date,
        titleSnapshot: Title? = nil
    ) {
        self.identity = identity
        self.kind = kind
        self.baseWeight = baseWeight
        self.recencyDate = recencyDate
        self.titleSnapshot = titleSnapshot
    }
}

// MARK: - Exclusions

public struct IdentitySet: Codable, Sendable, Equatable {
    public var keys: Set<String>
    public var imdbIDs: Set<String>

    public init(keys: Set<String> = [], imdbIDs: Set<String> = []) {
        self.keys = keys
        self.imdbIDs = imdbIDs
    }

    public mutating func insert(_ identity: TitleIdentity) {
        keys.insert(identity.key)
        if let imdb = identity.normalizedIMDbID {
            imdbIDs.insert(imdb)
        }
    }

    public func contains(_ identity: TitleIdentity) -> Bool {
        if keys.contains(identity.key) { return true }
        if let imdb = identity.normalizedIMDbID, imdbIDs.contains(imdb) { return true }
        return false
    }

    public var isEmpty: Bool { keys.isEmpty && imdbIDs.isEmpty }
}

/// Identity-aware exclusion sets. Matching uses kind + tmdbID and also falls
/// back to IMDb ID when both sides know it.
public struct RecommendationExclusions: Sendable, Equatable {
    /// Any Watch Progress, Mark Watched, or completed state.
    public var watchedOrInProgress: IdentitySet
    public var dismissed: IdentitySet
    public var disliked: IdentitySet
    public var library: IdentitySet
    public var liked: IdentitySet

    public init(
        watchedOrInProgress: IdentitySet = IdentitySet(),
        dismissed: IdentitySet = IdentitySet(),
        disliked: IdentitySet = IdentitySet(),
        library: IdentitySet = IdentitySet(),
        liked: IdentitySet = IdentitySet()
    ) {
        self.watchedOrInProgress = watchedOrInProgress
        self.dismissed = dismissed
        self.disliked = disliked
        self.library = library
        self.liked = liked
    }

    /// Excluded from every recommendation shelf: watched, in progress,
    /// dismissed, or explicitly disliked.
    public func isExcludedFromRecommendations(_ identity: TitleIdentity) -> Bool {
        watchedOrInProgress.contains(identity)
            || dismissed.contains(identity)
            || disliked.contains(identity)
    }

    /// Top Picks additionally excludes anything already in the Library and
    /// Titles the viewer explicitly liked.
    public func isExcludedFromTopPicks(_ identity: TitleIdentity) -> Bool {
        isExcludedFromRecommendations(identity)
            || library.contains(identity)
            || liked.contains(identity)
    }
}

// MARK: - Candidate provenance & reasons

public enum CandidateSource: String, Codable, Sendable, Hashable {
    case seedRecommendations
    case seedSimilar
    case discoverGenre
    case discoverKeyword
    case discoverPerson
    case trending
    case cinemetaTop
    case cinemetaRating

    public var isExploration: Bool {
        self == .trending
    }
}

public struct CandidateProvenance: Codable, Sendable, Hashable {
    public var source: CandidateSource
    public var seedKey: String?
    public var seedName: String?
    /// Genre, keyword, or person that produced a `/discover` or Cinemeta candidate.
    public var term: String?
    /// How closely the candidate resembles the seed, in (0, 1]. Nil means the
    /// source itself vouches for the link (TMDB recommendations).
    public var strength: Double?

    public init(
        source: CandidateSource,
        seedKey: String? = nil,
        seedName: String? = nil,
        term: String? = nil,
        strength: Double? = nil
    ) {
        self.source = source
        self.seedKey = seedKey
        self.seedName = seedName
        self.term = term
        self.strength = strength
    }

    /// Exploration candidates are generic trending/popular rows rather than
    /// rows tied to a seed, genre, keyword, or person.
    public var isExploration: Bool {
        switch source {
        case .trending:
            return true
        case .cinemetaTop, .cinemetaRating:
            return term == nil && seedKey == nil
        case .seedRecommendations, .seedSimilar, .discoverGenre, .discoverKeyword, .discoverPerson:
            return false
        }
    }
}

public struct RecommendationCandidate: Codable, Sendable, Hashable {
    public var features: TitleTasteFeatures
    public var provenance: [CandidateProvenance]

    public var identity: TitleIdentity { features.identity }
    public var key: String { features.key }

    public init(features: TitleTasteFeatures, provenance: [CandidateProvenance]) {
        self.features = features
        self.provenance = provenance
    }
}

public enum RecommendationReason: Codable, Sendable, Hashable {
    case becauseYouWatched(seedName: String)
    case becauseYouLiked(seedName: String)
    case moreLike(seedName: String)
    case moreLikeGenrePair(first: String, second: String?)
    case moreWithPerson(name: String)
    case moreKeyword(keyword: String)
    case highlyRated(genre: String?)
    case fromYourLibrary
    case popularPick

    public var text: String {
        switch self {
        case .becauseYouWatched(let seedName):
            return "Because you watched \(seedName)"
        case .becauseYouLiked(let seedName):
            return "Because you like \(seedName)"
        case .moreLike(let seedName):
            return "More like \(seedName)"
        case .moreLikeGenrePair(let first, let second):
            if let second, !second.isEmpty, second.caseInsensitiveCompare(first) != .orderedSame {
                return "More \(first) & \(second) picks"
            }
            return "More \(first) picks"
        case .moreWithPerson(let name):
            return "More with \(name)"
        case .moreKeyword(let keyword):
            return "More \(keyword) stories"
        case .highlyRated(let genre):
            if let genre, !genre.isEmpty {
                return "Highly rated \(genre)"
            }
            return "Highly rated"
        case .fromYourLibrary:
            return "From your Library"
        case .popularPick:
            return "Trending now"
        }
    }
}

public struct RankedTitle: Codable, Sendable, Hashable, Identifiable {
    public var identity: TitleIdentity
    public var title: Title
    public var features: TitleTasteFeatures
    public var score: Double
    public var featureSimilarity: Double
    public var negativePenalty: Double
    public var seedAffinity: Double
    public var ratingQuality: Double
    public var recency: Double
    public var reason: RecommendationReason
    public var sourceSeedKey: String?
    public var isExploration: Bool

    public var id: String { identity.key }
    public var reasonText: String { reason.text }

    public init(
        identity: TitleIdentity,
        title: Title,
        features: TitleTasteFeatures,
        score: Double,
        featureSimilarity: Double,
        negativePenalty: Double,
        seedAffinity: Double,
        ratingQuality: Double,
        recency: Double,
        reason: RecommendationReason,
        sourceSeedKey: String? = nil,
        isExploration: Bool = false
    ) {
        self.identity = identity
        self.title = title
        self.features = features
        self.score = score
        self.featureSimilarity = featureSimilarity
        self.negativePenalty = negativePenalty
        self.seedAffinity = seedAffinity
        self.ratingQuality = ratingQuality
        self.recency = recency
        self.reason = reason
        self.sourceSeedKey = sourceSeedKey
        self.isExploration = isExploration
    }

    private enum CodingKeys: String, CodingKey {
        case identity, title, features, score, featureSimilarity, negativePenalty, seedAffinity
        case ratingQuality, recency, reason, sourceSeedKey, isExploration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let features = try container.decode(TitleTasteFeatures.self, forKey: .features)
        self.features = features
        self.identity = try container.decodeIfPresent(TitleIdentity.self, forKey: .identity) ?? features.identity
        self.title = try container.decodeIfPresent(Title.self, forKey: .title) ?? features.title
        self.score = try container.decodeIfPresent(Double.self, forKey: .score) ?? 0
        self.featureSimilarity = try container.decodeIfPresent(Double.self, forKey: .featureSimilarity) ?? 0
        self.negativePenalty = try container.decodeIfPresent(Double.self, forKey: .negativePenalty) ?? 0
        self.seedAffinity = try container.decodeIfPresent(Double.self, forKey: .seedAffinity) ?? 0
        self.ratingQuality = try container.decodeIfPresent(Double.self, forKey: .ratingQuality) ?? 0
        self.recency = try container.decodeIfPresent(Double.self, forKey: .recency) ?? 0
        self.reason = try container.decodeIfPresent(RecommendationReason.self, forKey: .reason) ?? .popularPick
        self.sourceSeedKey = try container.decodeIfPresent(String.self, forKey: .sourceSeedKey)
        self.isExploration = try container.decodeIfPresent(Bool.self, forKey: .isExploration) ?? false
    }
}

// MARK: - Shelves & cached results

public enum ForYouShelfKind: String, Codable, Sendable, Hashable {
    case nextUp
    case topPicks
    case becauseYouWatched
    case taste
    case fromLibrary
}

public struct ForYouShelf: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var kind: ForYouShelfKind
    public var seedKey: String?
    public var items: [RankedTitle]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        kind: ForYouShelfKind,
        seedKey: String? = nil,
        items: [RankedTitle]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.seedKey = seedKey
        self.items = items
    }
}

public struct NextUpItem: Codable, Sendable, Hashable, Identifiable {
    public var identity: TitleIdentity
    public var series: Title
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var episodeName: String
    public var episodeOverview: String
    public var stillPath: String?
    public var airDateText: String?
    public var lastWatchedSeason: Int
    public var lastWatchedEpisode: Int
    /// Name of the Episode that was just finished, when metadata was available.
    public var lastWatchedEpisodeName: String?
    /// When that Episode was finished, used for the Home hero explanation.
    public var lastWatchedAt: Date?

    public var id: String { "\(identity.key):s\(seasonNumber)e\(episodeNumber)" }

    public var episodeTag: String { "S\(seasonNumber) · E\(episodeNumber)" }

    public var lastWatchedLabel: String { "S\(lastWatchedSeason) · E\(lastWatchedEpisode)" }

    public init(
        identity: TitleIdentity,
        series: Title,
        seasonNumber: Int,
        episodeNumber: Int,
        episodeName: String,
        episodeOverview: String = "",
        stillPath: String? = nil,
        airDateText: String? = nil,
        lastWatchedSeason: Int,
        lastWatchedEpisode: Int,
        lastWatchedEpisodeName: String? = nil,
        lastWatchedAt: Date? = nil
    ) {
        self.identity = identity
        self.series = series
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.episodeName = episodeName
        self.episodeOverview = episodeOverview
        self.stillPath = stillPath
        self.airDateText = airDateText
        self.lastWatchedSeason = lastWatchedSeason
        self.lastWatchedEpisode = lastWatchedEpisode
        self.lastWatchedEpisodeName = lastWatchedEpisodeName
        self.lastWatchedAt = lastWatchedAt
    }
}

/// Everything the Home shelves need, cached on disk per Profile so the last
/// run appears instantly while a quiet refresh runs.
public struct CachedForYouShelves: Codable, Sendable, Hashable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var profileID: UUID
    public var generatedAt: Date
    public var dayStamp: String
    public var fingerprint: String
    public var signalCount: Int
    public var isColdStart: Bool
    public var isPickerDismissed: Bool
    public var isEnabled: Bool
    public var candidateSource: String?
    public var configurationKey: String
    public var nextUp: [NextUpItem]
    public var shelves: [ForYouShelf]
    public var pickerSuggestions: [Title]

    public var hasPersonalShelves: Bool {
        !shelves.isEmpty || !nextUp.isEmpty
    }

    public init(
        profileID: UUID,
        generatedAt: Date,
        dayStamp: String,
        fingerprint: String,
        signalCount: Int,
        isColdStart: Bool,
        isPickerDismissed: Bool,
        isEnabled: Bool,
        candidateSource: String? = nil,
        configurationKey: String = "",
        nextUp: [NextUpItem] = [],
        shelves: [ForYouShelf] = [],
        pickerSuggestions: [Title] = []
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.profileID = profileID
        self.generatedAt = generatedAt
        self.dayStamp = dayStamp
        self.fingerprint = fingerprint
        self.signalCount = signalCount
        self.isColdStart = isColdStart
        self.isPickerDismissed = isPickerDismissed
        self.isEnabled = isEnabled
        self.candidateSource = candidateSource
        self.configurationKey = configurationKey
        self.nextUp = nextUp
        self.shelves = shelves
        self.pickerSuggestions = pickerSuggestions
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, profileID, generatedAt, dayStamp, fingerprint, signalCount
        case isColdStart, isPickerDismissed, isEnabled, candidateSource, configurationKey
        case nextUp, shelves, pickerSuggestions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.profileID = try container.decode(UUID.self, forKey: .profileID)
        self.generatedAt = try container.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date(timeIntervalSinceReferenceDate: 0)
        self.dayStamp = try container.decodeIfPresent(String.self, forKey: .dayStamp) ?? ""
        self.fingerprint = try container.decodeIfPresent(String.self, forKey: .fingerprint) ?? ""
        self.signalCount = try container.decodeIfPresent(Int.self, forKey: .signalCount) ?? 0
        self.isColdStart = try container.decodeIfPresent(Bool.self, forKey: .isColdStart) ?? true
        self.isPickerDismissed = try container.decodeIfPresent(Bool.self, forKey: .isPickerDismissed) ?? false
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.candidateSource = try container.decodeIfPresent(String.self, forKey: .candidateSource)
        self.configurationKey = try container.decodeIfPresent(String.self, forKey: .configurationKey) ?? ""
        self.nextUp = try container.decodeIfPresent([NextUpItem].self, forKey: .nextUp) ?? []
        self.shelves = try container.decodeIfPresent([ForYouShelf].self, forKey: .shelves) ?? []
        self.pickerSuggestions = try container.decodeIfPresent([Title].self, forKey: .pickerSuggestions) ?? []
    }
}

/// Deterministic 64-bit helpers. Swift's `Hasher` is randomly seeded per
/// process, so daily stability uses FNV-1a and SplitMix64 instead.
public enum StableRandom {
    public static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    public static func hex(_ value: UInt64) -> String {
        String(format: "%016llx", value)
    }

    public static func dayStamp(for date: Date, calendar: Calendar = utcCalendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    /// Stable per-Profile, per-day seed: identical within a UTC day, fresh the
    /// next day.
    public static func dailySeed(profileID: UUID, date: Date, calendar: Calendar = utcCalendar) -> UInt64 {
        fnv1a64("\(profileID.uuidString.lowercased())|\(dayStamp(for: date, calendar: calendar))")
    }

    /// SplitMix64 generator producing deterministic values in [0, 1).
    public struct Generator: Sendable {
        private var state: UInt64

        public init(seed: UInt64) {
            self.state = seed
        }

        public mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }

        public mutating func nextUnit() -> Double {
            Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
        }
    }
}
