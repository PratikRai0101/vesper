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
    static func plan(state: ProfileState) -> [LibraryThreePick] {
        let items = state.library
        guard !items.isEmpty else { return [] }

        func key(_ item: LibraryItem) -> String {
            TitleIdentity(title: item.title).key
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
        if let oldest = remaining(items, used: used).enumerated().min(by: { lhs, rhs in
            if lhs.element.addedAt != rhs.element.addedAt {
                return lhs.element.addedAt < rhs.element.addedAt
            }
            return lhs.offset < rhs.offset
        })?.element {
            append(oldest, reason: .savedLongest)
        }

        // 2. Most like what you finish: best genre overlap with finished Titles.
        let finishedGenres = genreAffinity(state: state)
        if picks.count < 3, !finishedGenres.isEmpty {
            var best: (item: LibraryItem, score: Double, offset: Int)?
            for (offset, item) in remaining(items, used: used).enumerated() {
                var score = 0.0
                for genre in item.title.genres {
                    score += finishedGenres[genre.lowercased()] ?? 0
                }
                guard score > 0 else { continue }
                if let current = best {
                    if score > current.score
                        || (score == current.score
                            && (item.title.rating ?? 0) > (current.item.title.rating ?? 0)) {
                        best = (item, score, offset)
                    }
                } else {
                    best = (item, score, offset)
                }
            }
            if let best {
                append(best.item, reason: .mostLikeWhatYouFinish)
            }
        }

        // 3. The shortest remaining Title with a known runtime.
        if picks.count < 3 {
            let withRuntime = remaining(items, used: used).filter {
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
        while picks.count < 3 {
            let remainingItems = remaining(items, used: used)
            guard let newest = remainingItems.max(by: { $0.addedAt < $1.addedAt }) else { break }
            append(newest, reason: .justAdded)
        }

        return picks
    }

    /// Three recommended Titles to start an empty Library with. Uses the
    /// same exclusions as Search so nothing already saved or watched appears.
    static func threeToStartWith(
        rankedPool: [RankedTitle],
        state: ProfileState,
        limit: Int = 3
    ) -> [RankedTitle] {
        SearchThreePlanner.threeYouHaventSeen(from: rankedPool, state: state, limit: limit)
    }

    private static func remaining(
        _ items: [LibraryItem],
        used: Set<String>
    ) -> [LibraryItem] {
        items.filter { !used.contains(TitleIdentity(title: $0.title).key) }
    }

    /// Genre weights from Titles the viewer finished: completed movie or
    /// Episode Watch Progress, or marked watched.
    private static func genreAffinity(state: ProfileState) -> [String: Double] {
        var lookup: [String: Title] = [:]
        for item in state.library {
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
        let snapshots = state.library.map(\.title)
        var finishedKeys = Set<String>()
        for feedback in state.recommendations.feedback where feedback.kind == .watched {
            finishedKeys.insert(feedback.titleKey)
        }
        for record in state.watchProgress where record.isCompleted {
            if let identity = TasteSignalBuilder.progressIdentity(
                for: record.target,
                snapshotIndex: snapshotsByKey(snapshots)
            ) {
                finishedKeys.insert(identity.key)
            }
        }
        // Titles in the Library that are explicitly marked watched through
        // feedback are already included; watchedTitles covers earlier plays.
        if finishedKeys.isEmpty {
            for title in state.watchedTitles {
                finishedKeys.insert(TitleIdentity(title: title).key)
            }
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
        return weights
    }

    private static func snapshotsByKey(_ titles: [Title]) -> [String: Title] {
        var result: [String: Title] = [:]
        for title in titles {
            result[TitleIdentity(title: title).key] = title
        }
        return result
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
