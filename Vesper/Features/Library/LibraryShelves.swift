import Foundation

// MARK: - Card label

/// The one-line watch state under a Library poster:
/// "5 min left", "2 of 3 watched", "Watched" or "Not started".
enum LibraryCardLabel {
    static func text(for summary: LibraryItemSummary) -> String {
        switch summary.status {
        case .watched:
            return "Watched"
        case .notStarted:
            return "Not started"
        case .watching:
            let title = summary.item.title
            switch title.kind {
            case .movie:
                if let total = title.runtimeMinutes, total > 0,
                   let fraction = summary.progressFraction {
                    let left = max(1, Int((Double(total) * (1 - fraction)).rounded()))
                    return "\(left) min left"
                }
                return "Watching"
            case .series:
                if let aired = summary.airedEpisodeCount, aired > 0,
                   summary.completedEpisodeCount > 0 {
                    return "\(summary.completedEpisodeCount) of \(aired) watched"
                }
                if let total = title.runtimeMinutes, total > 0,
                   let fraction = summary.progressFraction,
                   summary.completedEpisodeCount == 0 {
                    let left = max(1, Int((Double(total) * (1 - fraction)).rounded()))
                    return "\(left) min left"
                }
                return "Watching"
            }
        }
    }
}

// MARK: - Three you saved for later

/// One card in Library's "Three you saved for later" row. Every reason is
/// checked against the Library before it is attached.
struct LibraryThreePick: Identifiable, Hashable, Sendable {
    enum Reason: String, Hashable, Sendable {
        case savedLongest
        case mostLikeWhatYouFinish
        case shortest
        case justAdded

        var label: String {
            switch self {
            case .savedLongest: return "Saved the longest"
            case .mostLikeWhatYouFinish: return "Most like what you finish"
            case .shortest: return "The shortest"
            case .justAdded: return "Just added"
            }
        }
    }

    let identityKey: String
    let title: Title
    let reason: Reason

    var id: String { identityKey }

    var eyebrow: String { reason.label }

    var subtitle: String {
        if let runtime = VesperFormat.minutesText(title.runtimeMinutes) {
            return runtime
        }
        if let year = VesperFormat.year(from: title.releaseDate) {
            return year
        }
        return title.kind == .movie ? "Film" : "Series"
    }
}

/// Chooses three saved Titles, each for a different true reason, never the
/// same Title twice: the oldest save, the best match for finished Titles,
/// then the shortest (or the newest when no runtime is known).
enum LibraryThreePlanner {
    static func plan(state: ProfileState, count: Int = 3) -> [LibraryThreePick] {
        let items = state.library
        guard !items.isEmpty else { return [] }

        func key(_ item: LibraryItem) -> String {
            TitleIdentity(title: item.title).key
        }

        let history = completionHistory(state: state, items: items)
        // "Saved for later" means what is still waiting to be watched: prefer
        // Titles with no progress at all, and only fall back to started or
        // finished ones when there are too few not started.
        let notStarted = items.filter {
            let identity = key($0)
            return !history.finishedKeys.contains(identity) && !history.startedKeys.contains(identity)
        }
        let pool: [LibraryItem]
        if notStarted.count >= count {
            pool = notStarted
        } else {
            let started = items.filter {
                let identity = key($0)
                return history.startedKeys.contains(identity) && !history.finishedKeys.contains(identity)
            }
            let finished = items.filter { history.finishedKeys.contains(key($0)) }
            pool = notStarted + started + finished
        }

        var picks: [LibraryThreePick] = []
        var used = Set<String>()

        func append(_ item: LibraryItem, reason: LibraryThreePick.Reason) {
            let identityKey = key(item)
            guard used.insert(identityKey).inserted else { return }
            picks.append(
                LibraryThreePick(
                    identityKey: identityKey,
                    title: item.title,
                    reason: reason
                )
            )
        }

        // 1. Saved the longest: earliest addedAt, first in the Library on ties.
        if let oldest = remaining(pool, used: used).enumerated().min(by: { lhs, rhs in
            if lhs.element.addedAt != rhs.element.addedAt {
                return lhs.element.addedAt < rhs.element.addedAt
            }
            return lhs.offset < rhs.offset
        })?.element {
            append(oldest, reason: .savedLongest)
        }

        // 2. Most like what you finish: best genre overlap with finished
        // Titles, among Titles that are not themselves finished.
        if picks.count < count, !history.genreWeights.isEmpty {
            var best: LibraryItem?
            var bestScore = 0.0
            for item in remaining(pool, used: used)
            where !history.finishedKeys.contains(key(item)) {
                var score = 0.0
                for genre in item.title.genres {
                    score += history.genreWeights[genre.lowercased()] ?? 0
                }
                guard score > 0 else { continue }
                if let current = best, bestScore >= score {
                    if score == bestScore,
                       (item.title.rating ?? 0) > (current.title.rating ?? 0) {
                        best = item
                    }
                } else {
                    best = item
                    bestScore = score
                }
            }
            if let best {
                append(best, reason: .mostLikeWhatYouFinish)
            }
        }

        // 3. The shortest remaining Title with a known runtime.
        if picks.count < count {
            let withRuntime = remaining(pool, used: used).filter {
                ($0.title.runtimeMinutes ?? 0) > 0
            }
            if let shortest = withRuntime.min(by: { lhs, rhs in
                let left = lhs.title.runtimeMinutes ?? 0
                let right = rhs.title.runtimeMinutes ?? 0
                if left != right { return left < right }
                return lhs.addedAt > rhs.addedAt
            }) {
                append(shortest, reason: .shortest)
            }
        }

        // 4. Fill from the newest saves; each is the newest remaining Title.
        while picks.count < count {
            let remainingItems = remaining(pool, used: used)
            guard let newest = remainingItems.max(by: { $0.addedAt < $1.addedAt }) else { break }
            append(newest, reason: .justAdded)
        }

        return picks
    }

    /// Three recommended Titles to start an empty Library with. Uses the
    /// same exclusions as Search so nothing already saved or watched appears.
    static func threeToStartWith(
        rankedPool: [RankedTitle],
        pickerSuggestions: [Title] = [],
        state: ProfileState,
        limit: Int = 3
    ) -> [Title] {
        let ranked = SearchThreePlanner.threeYouHaventSeen(
            from: rankedPool,
            state: state,
            limit: limit
        )
        if !ranked.isEmpty { return ranked.map(\.title) }
        return SearchThreePlanner.threeYouHaventSeen(
            from: pickerSuggestions,
            state: state,
            limit: limit
        )
    }

    private static func remaining(
        _ items: [LibraryItem],
        used: Set<String>
    ) -> [LibraryItem] {
        items.filter { !used.contains(TitleIdentity(title: $0.title).key) }
    }

    private struct CompletionHistory {
        let finishedKeys: Set<String>
        let startedKeys: Set<String>
        let genreWeights: [String: Double]
    }

    /// Genre weights and identity sets from everything the viewer has started
    /// or finished: Watch Progress records, Mark Watched feedback, and played
    /// Titles kept in `watchedTitles`.
    private static func completionHistory(
        state: ProfileState,
        items: [LibraryItem]
    ) -> CompletionHistory {
        var lookup: [String: Title] = [:]
        for item in items {
            lookup[TitleIdentity(title: item.title).key] = item.title
        }
        for title in state.watchedTitles where lookup[TitleIdentity(title: title).key] == nil {
            lookup[TitleIdentity(title: title).key] = title
        }
        for feedback in state.recommendations.feedback {
            if let title = feedback.title, lookup[feedback.titleKey] == nil {
                lookup[feedback.titleKey] = title
            }
        }
        let titles = items.map(\.title)
        var snapshotIndex: [String: Title] = [:]
        for title in titles {
            snapshotIndex[TitleIdentity(title: title).key] = title
        }
        for title in state.watchedTitles where snapshotIndex[TitleIdentity(title: title).key] == nil {
            snapshotIndex[TitleIdentity(title: title).key] = title
        }
        var finishedKeys = Set<String>()
        var startedKeys = Set<String>()
        for feedback in state.recommendations.feedback where feedback.kind == .watched {
            finishedKeys.insert(feedback.titleKey)
            startedKeys.insert(feedback.titleKey)
        }
        for record in state.watchProgress {
            guard let identity = TasteSignalBuilder.progressIdentity(
                for: record.target,
                snapshotIndex: snapshotIndex
            ) else { continue }
            startedKeys.insert(identity.key)
            if record.isCompleted {
                finishedKeys.insert(identity.key)
            }
        }
        for title in state.watchedTitles {
            let key = TitleIdentity(title: title).key
            startedKeys.insert(key)
            finishedKeys.insert(key)
        }
        var weights: [String: Double] = [:]
        for key in finishedKeys {
            guard let title = lookup[key] else { continue }
            for genre in title.genres {
                let normalized = genre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normalized.isEmpty else { continue }
                weights[normalized, default: 0] += 1
            }
        }
        return CompletionHistory(
            finishedKeys: finishedKeys,
            startedKeys: startedKeys,
            genreWeights: weights
        )
    }
}

// MARK: - Session

/// Keeps the three saved Titles in place while the Library page is open.
/// Changing watch state does not move them; removing one from the Library
/// drops only that card and fills its place from the fresh choice.
struct LibraryThreeSession: Equatable, Sendable {
    private(set) var picks: [LibraryThreePick] = []
    private(set) var profileID: UUID?
    private(set) var isSettled = false

    func hasSettled(profileID: UUID?) -> Bool {
        isSettled && profileID != nil && self.profileID == profileID
    }

    mutating func update(
        fresh: [LibraryThreePick],
        libraryIdentities: Set<String>,
        profileID: UUID?
    ) {
        guard let profileID else {
            picks = []
            self.profileID = nil
            isSettled = false
            return
        }
        if isSettled, self.profileID == profileID {
            var seen = Set<String>()
            var next: [LibraryThreePick] = []
            for pick in picks
            where libraryIdentities.contains(pick.identityKey) && seen.insert(pick.identityKey).inserted {
                next.append(pick)
            }
            for pick in fresh where next.count < 3 && seen.insert(pick.identityKey).inserted {
                next.append(pick)
            }
            picks = next
            return
        }
        picks = Array(fresh.prefix(3))
        self.profileID = profileID
        isSettled = true
    }

    mutating func startOver() {
        isSettled = false
    }
}
