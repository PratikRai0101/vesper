import Foundation

// MARK: - Library filters & sorts

enum LibraryFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case movies
    case series
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .movies: return "Films"
        case .series: return "Series"
        case .videos: return "Videos"
        }
    }

    func matches(_ title: Title) -> Bool {
        switch self {
        case .all: return true
        case .movies: return title.kind == .movie
        case .series: return title.kind == .series
        case .videos: return false
        }
    }
}

/// Watch-progress-derived Library status.
public enum LibraryStatus: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case watching
    case notStarted
    case watched

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .watching: return "Watching"
        case .notStarted: return "Not Started"
        case .watched: return "Watched"
        }
    }
}

enum LibraryStatusFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case watching
    case notStarted
    case watched

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Any status"
        case .watching: return "Watching"
        case .notStarted: return "Not started"
        case .watched: return "Watched"
        }
    }

    var status: LibraryStatus? {
        switch self {
        case .all: return nil
        case .watching: return .watching
        case .notStarted: return .notStarted
        case .watched: return .watched
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable, Hashable {
    case bestMatch
    case recentlyAdded
    case recentlyWatched
    case releaseDate
    case rating
    case titleAZ
    case runtime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bestMatch: return "Best match for you"
        case .recentlyAdded: return "Recently added"
        case .recentlyWatched: return "Recently watched"
        case .releaseDate: return "Release date"
        case .rating: return "Rating"
        case .titleAZ: return "Title A–Z"
        case .runtime: return "Runtime"
        }
    }

    var shortTitle: String {
        switch self {
        case .bestMatch: return "Best match"
        case .recentlyWatched: return "Recently watched"
        case .releaseDate: return "Release date"
        case .titleAZ: return "Title A–Z"
        default: return title
        }
    }

    var systemImage: String {
        switch self {
        case .bestMatch: return "sparkles"
        case .recentlyAdded: return "clock"
        case .recentlyWatched: return "play.circle"
        case .releaseDate: return "calendar"
        case .rating: return "star"
        case .titleAZ: return "textformat.abc"
        case .runtime: return "timer"
        }
    }
}

// MARK: - Airing info

/// Per-series airing summary derived from Episode metadata. Cached per Profile
/// on disk so Library status and badges stay cheap.
public struct SeriesAiringInfo: Codable, Sendable, Hashable {
    public var airedEpisodeCount: Int?
    public var totalEpisodeCount: Int?
    public var nextEpisodeSeason: Int?
    public var nextEpisodeNumber: Int?
    public var nextEpisodeAirDate: Date?
    public var fetchedAt: Date

    public init(
        airedEpisodeCount: Int? = nil,
        totalEpisodeCount: Int? = nil,
        nextEpisodeSeason: Int? = nil,
        nextEpisodeNumber: Int? = nil,
        nextEpisodeAirDate: Date? = nil,
        fetchedAt: Date = Date()
    ) {
        self.airedEpisodeCount = airedEpisodeCount
        self.totalEpisodeCount = totalEpisodeCount
        self.nextEpisodeSeason = nextEpisodeSeason
        self.nextEpisodeNumber = nextEpisodeNumber
        self.nextEpisodeAirDate = nextEpisodeAirDate
        self.fetchedAt = fetchedAt
    }
}

// MARK: - Row summary

/// Everything a Library poster cell renders, computed once per data change so
/// `body` never does progress math, date parsing, or sorting for 1,000 items.
public struct LibraryItemSummary: Sendable, Hashable, Identifiable {
    public var identity: TitleIdentity
    public var item: LibraryItem
    public var status: LibraryStatus
    public var progressFraction: Double?
    public var completedEpisodeCount: Int
    public var airedEpisodeCount: Int?
    /// "1 episode left" / "3 left" for started series with unwatched aired episodes.
    public var newEpisodeText: String?
    /// Upcoming release or next Episode date, e.g. "New ep Sep 12" / "Coming Oct 3".
    public var upcomingText: String?
    public var lastWatchedAt: Date?
    public var bestMatchScore: Double

    public var id: String { identity.key }
    public var title: Title { item.title }
}

// MARK: - Library intelligence

public enum LibraryIntelligence {
    // MARK: Context

    /// Pre-indexed local state used by Library math without touching the
    /// network or re-scanning Watch Progress per item.
    public struct Context: Sendable {
        public var progressByKey: [String: [WatchProgress]]
        public var feedbackByKey: [String: RecommendationFeedback]
        public var airingByKey: [String: SeriesAiringInfo]
        public var bestMatchByKey: [String: Double]

        public init(
            profileState: ProfileState,
            airing: [String: SeriesAiringInfo] = [:],
            bestMatch: [String: Double] = [:]
        ) {
            var snapshots: [String: Title] = [:]
            for item in profileState.library {
                snapshots[TitleIdentity(title: item.title).key] = item.title
            }
            for feedback in profileState.recommendations.feedback {
                if snapshots[feedback.titleKey] == nil, let title = feedback.title {
                    snapshots[feedback.titleKey] = title
                }
            }
            var grouped: [String: [WatchProgress]] = [:]
            for record in profileState.watchProgress {
                guard let identity = TasteSignalBuilder.progressIdentity(
                    for: record.target,
                    snapshotIndex: snapshots
                ) else { continue }
                grouped[identity.key, default: []].append(record)
            }
            self.progressByKey = grouped
            self.feedbackByKey = profileState.recommendations.feedbackByKey
            self.airingByKey = airing
            self.bestMatchByKey = bestMatch
        }
    }

    // MARK: Status

    /// Derives Watching / Not Started / Watched. A series is only "Watched"
    /// when every aired Episode (season 1+) is complete in Watch Progress
    /// according to known airing info, or the viewer explicitly marked it
    /// watched; otherwise a started series stays "Watching".
    public static func status(
        for title: Title,
        context: Context
    ) -> LibraryStatus {
        let identity = TitleIdentity(title: title)
        let key = identity.key
        let feedback = context.feedbackByKey[key]
        if feedback?.kind == .watched {
            return .watched
        }
        let records = context.progressByKey[key] ?? []
        switch identity.kind {
        case .movie:
            guard let record = records.max(by: { $0.updatedAt < $1.updatedAt }) else {
                return .notStarted
            }
            if record.isCompleted { return .watched }
            if record.progressFraction > 0 || record.positionSeconds > 0 || record.durationSeconds > 0 {
                return .watching
            }
            return .notStarted
        case .series:
            let meaningful = records.filter { $0.isCompleted || $0.progressFraction > 0 }
            guard !meaningful.isEmpty else { return .notStarted }
            let completed = completedEpisodeKeys(records)
            let hasPartial = meaningful.contains { !$0.isCompleted && $0.progressFraction > 0 }
            if let aired = context.airingByKey[key]?.airedEpisodeCount {
                if aired > 0, completed.count >= aired, !hasPartial {
                    return .watched
                }
                return .watching
            }
            // Without known aired counts a series with any progress stays
            // Watching: it cannot be proven that every aired Episode is done.
            return .watching
        }
    }

    static func completedEpisodeKeys(_ records: [WatchProgress]) -> Set<String> {
        var keys = Set<String>()
        for record in records where record.isCompleted {
            if case .episode(_, let season, let episode) = record.target {
                guard season >= 1 else { continue }
                keys.insert("s\(season)e\(episode)")
            }
        }
        return keys
    }

    // MARK: Summary

    public static func summary(
        for item: LibraryItem,
        context: Context,
        now: Date = Date()
    ) -> LibraryItemSummary {
        let identity = TitleIdentity(title: item.title)
        let key = identity.key
        let status = status(for: item.title, context: context)
        let records = context.progressByKey[key] ?? []
        let airing = context.airingByKey[key]
        let bestMatch = context.bestMatchByKey[key] ?? fallbackBestMatch(for: item.title, context: context)

        var progressFraction: Double?
        var completedCount = 0
        var lastWatched: Date?
        var newEpisodeText: String?
        var upcomingText: String?

        switch identity.kind {
        case .movie:
            if let record = records.max(by: { $0.updatedAt < $1.updatedAt }) {
                lastWatched = record.updatedAt
                if status == .watching {
                    let fraction = record.progressFraction
                    if fraction > 0 { progressFraction = min(0.98, max(0.02, fraction)) }
                }
            }
            if status != .watched, let releaseDate = parseDay(item.title.releaseDate), releaseDate > now {
                upcomingText = "Coming \(shortDay(releaseDate))"
            }
        case .series:
            let completed = completedEpisodeKeys(records)
            completedCount = completed.count
            let partialRecords = records.filter { !$0.isCompleted && $0.progressFraction > 0 }
            let partial = partialRecords.max { $0.updatedAt < $1.updatedAt }
            lastWatched = records.map(\.updatedAt).max()
            let aired = airing?.airedEpisodeCount

            if status == .watching {
                if let partial {
                    progressFraction = min(0.98, max(0.02, partial.progressFraction))
                } else if let aired, aired > 0 {
                    progressFraction = min(0.98, max(0.02, Double(completedCount) / Double(aired)))
                }
            }
            if status != .watched, let aired {
                let remaining = max(0, aired - completedCount)
                if remaining > 0 {
                    if status == .watching {
                        newEpisodeText = remaining == 1 ? "1 episode left" : "\(remaining) left"
                    } else if status == .notStarted {
                        newEpisodeText = remaining == 1 ? "1 episode" : "\(remaining) episodes"
                    }
                }
            }
            if let info = airing,
               let nextDate = info.nextEpisodeAirDate,
               nextDate > now {
                upcomingText = "New ep \(shortDay(nextDate))"
            } else if status != .watched,
                      let releaseDate = parseDay(item.title.releaseDate),
                      releaseDate > now {
                upcomingText = "Coming \(shortDay(releaseDate))"
            }
        }

        return LibraryItemSummary(
            identity: identity,
            item: item,
            status: status,
            progressFraction: progressFraction,
            completedEpisodeCount: completedCount,
            airedEpisodeCount: airing?.airedEpisodeCount,
            newEpisodeText: newEpisodeText,
            upcomingText: upcomingText,
            lastWatchedAt: lastWatched,
            bestMatchScore: bestMatch
        )
    }

    public static func summaries(
        items: [LibraryItem],
        context: Context,
        now: Date = Date()
    ) -> [LibraryItemSummary] {
        items.map { summary(for: $0, context: context, now: now) }
    }

    /// Fallback fit score from local metadata only, used by Best Match and
    /// "Surprise Me" before any taste profile has been computed.
    static func fallbackBestMatch(for title: Title, context: Context) -> Double {
        let identity = TitleIdentity(title: title)
        let statusWeight: Double
        switch status(for: title, context: context) {
        case .notStarted: statusWeight = 0.05
        case .watching: statusWeight = 0.03
        case .watched: statusWeight = 0.0
        }
        let rating = (title.rating ?? 0) / 10.0
        return statusWeight + 0.25 * rating
    }

    // MARK: Filtering & sorting

    static func filter(
        summaries: [LibraryItemSummary],
        kind: LibraryFilter,
        status: LibraryStatusFilter,
        genre: String?,
        searchText: String
    ) -> [LibraryItemSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let genreKey = genre?.lowercased()
        return summaries.filter { summary in
            let title = summary.item.title
            guard kind.matches(title) else { return false }
            if let wanted = status.status, summary.status != wanted { return false }
            if let genreKey, !genreKey.isEmpty {
                let wanted = GenreVocabulary.canonical(genreKey)
                guard title.genres.contains(where: {
                    GenreVocabulary.canonical($0).lowercased() == wanted.lowercased()
                        || $0.lowercased() == genreKey
                }) else { return false }
            }
            if !query.isEmpty {
                let nameMatches = title.name.lowercased().contains(query)
                let genreMatches = title.genres.contains { $0.lowercased().contains(query) }
                let overviewMatches = title.overview.lowercased().contains(query)
                let yearMatches = (VesperFormat.year(from: title.releaseDate) ?? "").contains(query)
                guard nameMatches || genreMatches || overviewMatches || yearMatches else { return false }
            }
            return true
        }
    }

    static func sort(
        _ summaries: [LibraryItemSummary],
        by sort: LibrarySort
    ) -> [LibraryItemSummary] {
        summaries.sorted { lhs, rhs in
            compare(lhs, rhs, by: sort)
        }
    }

    private static func compare(
        _ lhs: LibraryItemSummary,
        _ rhs: LibraryItemSummary,
        by sort: LibrarySort
    ) -> Bool {
        let left = lhs.item
        let right = rhs.item
        switch sort {
        case .bestMatch:
            if lhs.bestMatchScore != rhs.bestMatchScore { return lhs.bestMatchScore > rhs.bestMatchScore }
            let lr = left.title.rating ?? -1
            let rr = right.title.rating ?? -1
            if lr != rr { return lr > rr }
            return tieBreak(left.title, right.title)
        case .recentlyAdded:
            if left.addedAt != right.addedAt { return left.addedAt > right.addedAt }
            return tieBreak(left.title, right.title)
        case .recentlyWatched:
            switch (lhs.lastWatchedAt, rhs.lastWatchedAt) {
            case let (l?, r?) where l != r:
                return l > r
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            default:
                break
            }
            if left.addedAt != right.addedAt { return left.addedAt > right.addedAt }
            return tieBreak(left.title, right.title)
        case .releaseDate:
            let ld = left.title.releaseDate ?? ""
            let rd = right.title.releaseDate ?? ""
            if ld != rd {
                if ld.isEmpty { return false }
                if rd.isEmpty { return true }
                return ld > rd
            }
            return tieBreak(left.title, right.title)
        case .rating:
            let lr = left.title.rating ?? -1
            let rr = right.title.rating ?? -1
            if lr != rr { return lr > rr }
            return tieBreak(left.title, right.title)
        case .titleAZ:
            return tieBreak(left.title, right.title)
        case .runtime:
            switch (left.title.runtimeMinutes, right.title.runtimeMinutes) {
            case let (l?, r?) where l != r:
                return l < r
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            default:
                return tieBreak(left.title, right.title)
            }
        }
    }

    private static func tieBreak(_ lhs: Title, _ rhs: Title) -> Bool {
        let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
        return lhs.tmdbID < rhs.tmdbID
    }

    /// Distinct genres present in the Library, alphabetically sorted.
    public static func availableGenres(items: [LibraryItem]) -> [String] {
        var seen = Set<String>()
        var genres: [String] = []
        for item in items {
            for rawGenre in item.title.genres {
                let trimmed = GenreVocabulary.canonical(rawGenre)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = trimmed.lowercased()
                if seen.insert(key).inserted {
                    genres.append(trimmed)
                }
            }
        }
        return genres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: Surprise Me

    /// Picks an unwatched Title weighted by its taste fit. `randomUnit` is
    /// injected in [0, 1) so the pick is deterministic in tests.
    public static func surprisePick(
        summaries: [LibraryItemSummary],
        randomUnit: Double
    ) -> LibraryItemSummary? {
        let unwatched = summaries.filter { $0.status != .watched }
        guard !unwatched.isEmpty else { return nil }
        // Softmax-style weights over fit scores; always-positive weight so a
        // cold Library still rotates through everything.
        let scores = unwatched.map(\.bestMatchScore)
        let maxScore = scores.max() ?? 0
        let weights = scores.map { max(0.05, exp(($0 - maxScore) * 4.0)) }
        let total = weights.reduce(0, +)
        guard total > 0 else { return nil }
        let unit = min(max(randomUnit, 0), 0.999999999)
        let target = unit * total
        var cumulative = 0.0
        for (index, weight) in weights.enumerated() {
            cumulative += weight
            if target <= cumulative { return unwatched[index] }
        }
        return unwatched.last
    }

    /// Best-match fit scores for every Library Title from the current taste
    /// profile. Pure and synchronous; runs off the main actor in the service
    /// and is cached as a dictionary for O(1) row lookups.
    public static func bestMatchScores(
        items: [LibraryItem],
        profile: TasteProfile,
        featuresByKey: [String: TitleTasteFeatures] = [:],
        now: Date = Date(),
        config: RecommendationConfiguration = .default
    ) -> [String: Double] {
        var scores: [String: Double] = [:]
        for item in items {
            let key = TitleIdentity(title: item.title).key
            let features = featuresByKey[key] ?? TitleTasteFeatures.base(from: item.title)
            let match = RecommendationMath.featureMatch(candidate: features, profile: profile, config: config)
            let quality = RecommendationMath.ratingQuality(
                rating: features.rating,
                voteCount: features.voteCount,
                config: config
            )
            let recency = RecommendationMath.recency(releaseYear: features.releaseYear, now: now, config: config)
            scores[key] = config.featureWeight * match.positive
                + config.ratingWeight * quality
                + config.recencyWeight * recency
                - config.negativeWeight * match.negative
        }
        return scores
    }

    // MARK: Date helpers

    static func parseDay(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return nil }
        let parts = trimmed.prefix(10).split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.timeZone = TimeZone(secondsFromGMT: 0)
        return StableRandom.utcCalendar.date(from: components)
    }

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = StableRandom.utcCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    static func shortDay(_ date: Date) -> String {
        shortDayFormatter.string(from: date)
    }
}
