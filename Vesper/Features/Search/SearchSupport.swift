import Foundation

// MARK: - Filter

enum SearchFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case films
    case series
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .films: return "Films"
        case .series: return "Series"
        case .videos: return "Videos"
        }
    }

    func matches(_ title: Title) -> Bool {
        switch self {
        case .all: return true
        case .films: return title.kind == .movie
        case .series: return title.kind == .series
        case .videos: return false
        }
    }
}

// MARK: - Best match ordering

/// Orders search answers so the closest name match is first. Stable: equal
/// scores keep the source's original order.
enum SearchRanking {
    static func bestMatchFirst(_ titles: [Title], for rawQuery: String) -> [Title] {
        let query = normalized(rawQuery)
        guard !query.isEmpty else { return titles }
        return titles.enumerated()
            .sorted { lhs, rhs in
                let left = score(lhs.element.name, query: query)
                let right = score(rhs.element.name, query: query)
                if left != right { return left > right }
                // Equally good names: the ones with a picture first.
                let leftHasArt = hasArtwork(lhs.element)
                if leftHasArt != hasArtwork(rhs.element) { return leftHasArt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func hasArtwork(_ title: Title) -> Bool {
        title.backdropPath != nil || title.posterPath != nil
    }

    private static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func score(_ rawName: String, query: String) -> Int {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return 0 }
        if name == query { return 100 }
        if name.hasPrefix(query) { return 80 }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(query) }) { return 65 }
        if name.contains(query) { return 50 }
        let queryTokens = Set(query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        guard !queryTokens.isEmpty else { return 0 }
        let nameTokens = Set(words.map(String.init))
        let overlap = queryTokens.intersection(nameTokens).count
        if overlap > 0 {
            return 20 + overlap * 5
        }
        return 0
    }
}

// MARK: - Did you mean

/// Finds a real alternative spelling from recent searches and known Titles.
/// Returns nil when nothing is close enough, so the suggestion is left out.
enum SearchSuggestion {
    private struct Candidate {
        let text: String
        let isRecent: Bool
        let order: Int
    }

    static func suggestion(
        for rawQuery: String,
        recentSearches: [String],
        knownTitles: [Title]
    ) -> String? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard query.count >= 2 else { return nil }

        var candidates: [Candidate] = []
        var seenRecent = Set<String>()
        for (index, recent) in recentSearches.enumerated() {
            let trimmed = recent.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.lowercased()
            guard !key.isEmpty, key != query, seenRecent.insert(key).inserted else { continue }
            candidates.append(Candidate(text: trimmed, isRecent: true, order: index))
        }
        var seenTitles = Set<String>()
        for title in knownTitles {
            let name = title.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.lowercased()
            guard !key.isEmpty, key != query, seenTitles.insert(key).inserted else { continue }
            candidates.append(Candidate(text: name, isRecent: false, order: candidates.count))
        }

        struct Match {
            let candidate: Candidate
            let distance: Int
            let extraLength: Int
        }

        var best: Match?
        for candidate in candidates {
            let key = candidate.text.lowercased()
            guard let distance = distance(to: key, from: query) else { continue }
            let extraLength = abs(key.count - query.count)
            let match = Match(
                candidate: candidate,
                distance: distance,
                extraLength: extraLength
            )
            if let current = best {
                if match.distance != current.distance {
                    if match.distance < current.distance { best = match }
                } else if match.candidate.isRecent != current.candidate.isRecent {
                    if match.candidate.isRecent { best = match }
                } else if match.extraLength != current.extraLength {
                    if match.extraLength < current.extraLength { best = match }
                } else if match.candidate.order < current.candidate.order {
                    best = match
                }
            } else {
                best = match
            }
        }
        return best?.candidate.text
    }

    /// Edit distance from the query to the whole candidate or to one of its
    /// words. A prefix of the query counts as a completion.
    private static func distance(to candidate: String, from query: String) -> Int? {
        let allowed = maxDistance(for: query.count)
        if candidate.hasPrefix(query), candidate.count > query.count {
            return min(allowed, 1)
        }
        var best = editDistance(candidate, query)
        let words = candidate.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        for word in words {
            if word.hasPrefix(query), word.count > query.count {
                best = min(best, 1)
            }
            best = min(best, editDistance(word, query))
        }
        guard best <= allowed else { return nil }
        return best
    }

    static func maxDistance(for length: Int) -> Int {
        if length >= 9 { return 3 }
        if length >= 7 { return 2 }
        if length >= 4 { return 1 }
        return 0
    }

    /// Optimal string alignment distance (allows adjacent transpositions).
    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var matrix = Array(
            repeating: Array(repeating: 0, count: b.count + 1),
            count: a.count + 1
        )
        for i in 0...a.count { matrix[i][0] = i }
        for j in 0...b.count { matrix[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(
                    matrix[i - 1][j] + 1,
                    matrix[i][j - 1] + 1,
                    matrix[i - 1][j - 1] + cost
                )
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, matrix[i - 2][j - 2] + 1)
                }
                matrix[i][j] = value
            }
        }
        return matrix[a.count][b.count]
    }
}

// MARK: - Empty and unavailable states

struct SearchEmptyCopy: Equatable {
    enum Style: Equatable {
        case nothingFound
        case filtered
        case unreachable
    }

    let style: Style
    let title: String
    let message: String?
    let suggestion: String?
    let actionTitle: String?
}

enum SearchEmptyStateBuilder {
    /// Nothing found and unreachable are deliberately different screens.
    static func copy(
        query: String,
        filter: SearchFilter,
        totalResultCount: Int,
        isOffline: Bool,
        errorMessage: String?,
        suggestion: String?
    ) -> SearchEmptyCopy? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if errorMessage != nil || isOffline {
            if isOffline {
                return SearchEmptyCopy(
                    style: .unreachable,
                    title: "No internet",
                    message: "Connect to Wi-Fi or a hotspot, then search again. Your recent searches are still here.",
                    suggestion: nil,
                    actionTitle: "Try again"
                )
            }
            return SearchEmptyCopy(
                style: .unreachable,
                title: "Search is not answering",
                message: "TMDB and the catalog Addon did not answer. Check your connection, then try again.",
                suggestion: nil,
                actionTitle: "Try again"
            )
        }
        if totalResultCount > 0, filter != .all {
            return SearchEmptyCopy(
                style: .filtered,
                title: "No \(filter.title.lowercased()) called “\(trimmed)”",
                message: nil,
                suggestion: nil,
                actionTitle: "Show all results"
            )
        }
        return SearchEmptyCopy(
            style: .nothingFound,
            title: "Nothing called “\(trimmed)”",
            message: nil,
            suggestion: suggestion,
            actionTitle: nil
        )
    }
}

// MARK: - Three you haven't seen

enum SearchThreePlanner {
    /// Three Titles from the recommender that are not already saved, watched
    /// or started, never the same Title twice.
    static func threeYouHaventSeen(
        from rankedPool: [RankedTitle],
        state: ProfileState,
        limit: Int = 3
    ) -> [RankedTitle] {
        let filters = exclusionFilters(state: state)
        var seen = Set<String>()
        var picks: [RankedTitle] = []
        for ranked in rankedPool {
            let identity = ranked.identity
            guard isAllowed(identity, filters: filters),
                  seen.insert(identity.key).inserted else { continue }
            picks.append(ranked)
            if picks.count >= limit { break }
        }
        return picks
    }

    /// Same rules for plain Titles (cold-start recommender suggestions).
    static func threeYouHaventSeen(
        from titles: [Title],
        state: ProfileState,
        limit: Int = 3
    ) -> [Title] {
        let filters = exclusionFilters(state: state)
        var seen = Set<String>()
        var picks: [Title] = []
        for title in titles {
            let identity = TitleIdentity(title: title)
            guard isAllowed(identity, filters: filters),
                  seen.insert(identity.key).inserted else { continue }
            picks.append(title)
            if picks.count >= limit { break }
        }
        return picks
    }

    private struct ExclusionFilters {
        let exclusions: RecommendationExclusions
        let watchedTitles: IdentitySet
    }

    private static func exclusionFilters(state: ProfileState) -> ExclusionFilters {
        let exclusions = TasteSignalBuilder.exclusions(from: state)
        var watchedTitles = IdentitySet()
        for title in state.watchedTitles {
            watchedTitles.insert(TitleIdentity(title: title))
        }
        return ExclusionFilters(exclusions: exclusions, watchedTitles: watchedTitles)
    }

    private static func isAllowed(
        _ identity: TitleIdentity,
        filters: ExclusionFilters
    ) -> Bool {
        !filters.exclusions.watchedOrInProgress.contains(identity)
            && !filters.watchedTitles.contains(identity)
            && !filters.exclusions.library.contains(identity)
            && !filters.exclusions.dismissed.contains(identity)
            && !filters.exclusions.disliked.contains(identity)
    }
}
