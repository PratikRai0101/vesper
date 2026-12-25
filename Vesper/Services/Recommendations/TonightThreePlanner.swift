import Foundation

/// One of the three cards in Home's "Three for tonight" row and the title the
/// hero spotlights when selected.
struct TonightPick: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable, Hashable {
        case finish
        case nextEpisode
        case newToYou
        case notStarted

        var label: String {
            switch self {
            case .finish: return "Finish it"
            case .nextEpisode: return "Next episode"
            case .newToYou: return "New to you"
            case .notStarted: return "Not started"
            }
        }
    }

    let id: String
    let kind: Kind
    let title: Title
    var progress: Double? = nil
    var positionSeconds: Double? = nil
    var durationSeconds: Double? = nil
    var episodeSeason: Int? = nil
    var episodeNumber: Int? = nil
    var episodeName: String? = nil
    var stillPath: String? = nil
    var lastWatchedSeason: Int? = nil
    var lastWatchedEpisode: Int? = nil
    var lastWatchedEpisodeName: String? = nil
    var lastWatchedAt: Date? = nil
    var recommendationReason: String? = nil
    var downloadID: String? = nil
    var isOffline: Bool = false

    var eyebrow: String { kind.label }

    var episodeTag: String? {
        guard let season = episodeSeason, let number = episodeNumber else { return nil }
        return "S\(season) · E\(number)"
    }

    /// Whole minutes shown for progress, falling back to the Title runtime.
    var totalMinutes: Int? {
        if let durationSeconds, durationSeconds > 0 {
            return max(1, Int((durationSeconds / 60).rounded()))
        }
        if let runtime = title.runtimeMinutes, runtime > 0 { return runtime }
        return nil
    }

    var minutesLeft: Int? {
        if let positionSeconds, let durationSeconds, durationSeconds > 0 {
            return max(1, Int(((durationSeconds - positionSeconds) / 60).rounded()))
        }
        if let total = totalMinutes, let progress {
            return max(1, Int((Double(total) * (1 - progress)).rounded()))
        }
        return nil
    }

    /// "5 min left" style sub line used on the Continue Watching card.
    var shortLeftLabel: String? {
        guard let minutesLeft else { return nil }
        return "\(minutesLeft) min left"
    }

    /// One line about the Title under the hero logo.
    var heroSubline: String {
        switch kind {
        case .finish:
            if let left = minutesLeft, let total = totalMinutes {
                return left < total ? "\(left) of \(total) min left" : "\(left) min left"
            }
            if let left = minutesLeft { return "\(left) min left" }
            return "Resume"
        case .nextEpisode:
            if let number = episodeNumber {
                if let name = episodeName, !name.isEmpty {
                    return "Episode \(number) · \(name)"
                }
                return "Episode \(number)"
            }
            return "Next episode"
        case .newToYou, .notStarted:
            return Self.metadataLine(for: title)
        }
    }

    /// One sentence of why the pick is here (the hero's supporting line).
    var heroSentence: String {
        switch kind {
        case .finish:
            return "Starts where you stopped."
        case .nextEpisode:
            let finishedName: String?
            if let name = lastWatchedEpisodeName, !name.isEmpty {
                finishedName = name
            } else if let number = lastWatchedEpisode {
                finishedName = "Episode \(number)"
            } else {
                finishedName = nil
            }
            if let finishedName {
                if let lastWatchedAt {
                    return "You finished \(finishedName) on \(Self.weekdayName(for: lastWatchedAt))."
                }
                return "You finished \(finishedName)."
            }
            if let overview = Self.firstSentence(title.overview) { return overview }
            return "The next Episode after what you watched."
        case .newToYou:
            if let overview = Self.firstSentence(title.overview) { return overview }
            if let reason = recommendationReason, !reason.isEmpty { return reason }
            return "A new pick from your taste."
        case .notStarted:
            if let overview = Self.firstSentence(title.overview) { return overview }
            return "Saved on this iPad."
        }
    }

    /// 16:9 row/still artwork: Episode still when known, else backdrop.
    var rowImageURL: URL? {
        if let stillPath, let url = TMDBImageURL.still(stillPath, size: "w780") {
            return url
        }
        return TMDBImageURL.backdrop(title.backdropPath, size: "w780")
            ?? TMDBImageURL.poster(title.posterPath, size: "w500")
    }

    var heroBackdropURL: URL? {
        TMDBImageURL.backdrop(title.backdropPath, size: "w1280")
            ?? TMDBImageURL.poster(title.posterPath, size: "w780")
    }

    var posterURL: URL? {
        TMDBImageURL.poster(title.posterPath, size: "w500")
    }

    var accessibilityLabel: String {
        var parts = [kind.label, title.name]
        if let episodeTag { parts.append(episodeTag) }
        if let episodeName, !episodeName.isEmpty, kind == .nextEpisode {
            parts.append(episodeName)
        }
        return parts.joined(separator: ", ")
    }

    static func metadataLine(for title: Title) -> String {
        var parts: [String] = []
        if let genre = title.genres.first, !genre.isEmpty {
            parts.append(genre)
        }
        if let year = year(from: title.releaseDate) {
            parts.append(year)
        }
        if let runtime = title.runtimeMinutes, runtime > 0 {
            parts.append("\(runtime) min")
        }
        if parts.isEmpty {
            parts.append(title.kind == .movie ? "Film" : "Series")
        }
        return parts.joined(separator: " · ")
    }

    static func weekdayName(for date: Date, calendar: Calendar = .current) -> String {
        let names = [
            "Sunday", "Monday", "Tuesday", "Wednesday",
            "Thursday", "Friday", "Saturday"
        ]
        let index = calendar.component(.weekday, from: date) - 1
        return names.indices.contains(index) ? names[index] : "Sunday"
    }

    static func year(from releaseDate: String?) -> String? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        let prefix = String(releaseDate.prefix(4))
        return Int(prefix) != nil ? prefix : nil
    }

    /// The first sentence, skipping stops that only end an abbreviation
    /// such as "Dr." or "Mr.".
    static func firstSentence(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var search = trimmed.startIndex..<trimmed.endIndex
        while let stop = trimmed.range(of: "[.!?] ", options: .regularExpression, range: search) {
            let sentence = String(trimmed[..<trimmed.index(before: stop.upperBound)])
            let lastWord = sentence.split(separator: " ").last ?? ""
            if sentence.count >= 25, lastWord.count > 3 { return sentence }
            search = stop.upperBound..<trimmed.endIndex
        }
        return trimmed
    }
}

/// Input for the pure Home picks planner.
struct TonightThreeInput {
    var profileState: ProfileState = ProfileState()
    /// Freshly resolved Titles keyed by `Title.id`, e.g. from Continue Watching.
    var resolvedTitles: [String: Title] = [:]
    var nextUp: [NextUpItem] = []
    var recommendations: [RankedTitle] = []
    var discovery: [Title] = []
    var completedDownloads: [DownloadItem] = []
    var now: Date = Date()
}

/// Chooses "Three for tonight" from Watch Progress, Next Up from
/// `NextUpPlanner`/`RecommendationService`, recommendations and discovery.
enum TonightThreePlanner {
    // MARK: - Online plan

    static func plan(_ input: TonightThreeInput) -> TonightThreePlan {
        let lookup = titleLookup(input)
        let state = input.profileState
        let unfinished = state.watchProgress
            .filter { !$0.isCompleted && ($0.positionSeconds > 0 || $0.durationSeconds > 0) }
            .sorted { $0.updatedAt > $1.updatedAt }

        var excludedIDs = Set<String>()
        var excludedKeys = Set<String>()

        func exclude(_ title: Title) {
            excludedIDs.insert(title.id)
            excludedKeys.insert(TitleIdentity(title: title).key)
        }

        for item in state.library { exclude(item.title) }
        for progress in state.watchProgress {
            excludedIDs.insert(progress.target.titleID)
            if let title = lookup[progress.target.titleID] { exclude(title) }
        }
        for feedback in state.recommendations.feedback {
            if let title = feedback.title { exclude(title) }
            excludedKeys.insert(feedback.identity.key)
            excludedIDs.insert("tmdb:\(feedback.tmdbID)")
        }
        for item in input.nextUp { exclude(item.series) }

        // 1. Finish what is in progress.
        var finishChoice: TonightPick?
        for progress in unfinished {
            guard let title = lookup[progress.target.titleID] else { continue }
            finishChoice = makeFinishPick(for: progress, title: title)
            break
        }
        if let finishChoice { exclude(finishChoice.title) }

        // 2. The next Episode of a series being watched.
        var nextChoice: TonightPick?
        for item in input.nextUp {
            let key = item.identity.key
            if excludedKeys.contains(key), let finish = finishChoice,
               TitleIdentity(title: finish.title).key == key {
                continue
            }
            if let finish = finishChoice, finish.title.id == item.series.id {
                continue
            }
            nextChoice = nextEpisodePick(for: item)
            break
        }
        if let nextChoice { exclude(nextChoice.title) }

        // 3. Something new: recommendations first, then discovery fallback.
        var reasonsByKey: [String: String] = [:]
        for ranked in input.recommendations {
            let key = ranked.identity.key
            if reasonsByKey[key] == nil {
                reasonsByKey[key] = ranked.reason.text
            }
        }

        var seenPoolKeys = Set<String>()
        var pool: [Title] = []
        func addCandidate(_ title: Title) {
            let key = TitleIdentity(title: title).key
            guard !seenPoolKeys.contains(key),
                  !excludedKeys.contains(key),
                  !excludedIDs.contains(title.id) else { return }
            seenPoolKeys.insert(key)
            pool.append(title)
        }
        for ranked in input.recommendations { addCandidate(ranked.title) }
        for title in input.discovery { addCandidate(title) }

        var initial: [TonightPick] = []
        if let finishChoice { initial.append(finishChoice) }
        if let nextChoice { initial.append(nextChoice) }

        // At most one Blender Studio film among the three, so the built-in
        // catalogue never crowds out everything else.
        func hasStudio(_ picks: [TonightPick]) -> Bool {
            picks.contains { BlenderStudioCatalog.isBuiltIn($0.title) }
        }
        var skipped: [Title] = []
        while initial.count < 3, !pool.isEmpty {
            let title = pool.removeFirst()
            if BlenderStudioCatalog.isBuiltIn(title), hasStudio(initial) {
                skipped.append(title)
                continue
            }
            let key = TitleIdentity(title: title).key
            initial.append(newToYouPick(for: title, reason: reasonsByKey[key]))
        }

        // With nothing else to offer, they may fill the row.
        while initial.count < 3, !skipped.isEmpty {
            initial.append(newToYouPick(for: skipped.removeFirst(), reason: nil))
        }

        let others = (skipped + pool).map { title in
            newToYouPick(for: title, reason: reasonsByKey[TitleIdentity(title: title).key])
        }
        return TonightThreePlan(initial: initial, others: others)
    }

    /// Titles that are no longer "new": started, watched or judged.
    static func finishedKeys(_ input: TonightThreeInput) -> Set<String> {
        let lookup = titleLookup(input)
        var keys = Set(input.profileState.recommendations.feedback.map(\.identity.key))
        for progress in input.profileState.watchProgress {
            if let title = lookup[progress.target.titleID] {
                keys.insert(TitleIdentity(title: title).key)
            }
        }
        return keys
    }

    // MARK: - Offline plan

    /// Three finished Downloads: one to finish, the next Episode, then
    /// whatever else is saved. Never includes unfinished Downloads.
    static func offlinePicks(_ input: TonightThreeInput) -> [TonightPick] {
        let lookup = titleLookup(input)
        let completed = input.completedDownloads
            .filter { $0.state == .completed }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }

        let unfinishedProgress = input.profileState.watchProgress
            .filter { !$0.isCompleted && ($0.positionSeconds > 0 || $0.durationSeconds > 0) }
            .sorted { $0.updatedAt > $1.updatedAt }

        var finishPicks: [TonightPick] = []
        var nextPicks: [TonightPick] = []
        var notStartedPicks: [TonightPick] = []
        var seenDownloadKeys = Set<String>()

        for download in completed {
            let key = "\(download.titleID)|\(download.episodeID ?? "")"
            guard seenDownloadKeys.insert(key).inserted else { continue }
            let title = resolveDownloadTitle(download, lookup: lookup)

            if let progress = unfinishedProgress.first(where: { matches($0, download: download) }) {
                finishPicks.append(
                    offlineFinishPick(download: download, progress: progress, title: title)
                )
                continue
            }

            if let item = nextUpItem(matching: download, in: input.nextUp) {
                nextPicks.append(offlineNextPick(download: download, item: item))
                continue
            }

            notStartedPicks.append(
                TonightPick(
                    id: "offline:\(download.id)",
                    kind: .notStarted,
                    title: title,
                    downloadID: download.id,
                    isOffline: true
                )
            )
        }

        return Array((finishPicks + nextPicks + notStartedPicks).prefix(3))
    }

    // MARK: - Pick builders

    private static func makeFinishPick(for progress: WatchProgress, title: Title) -> TonightPick {
        let kind: TonightPick.Kind = .finish
        let episode: (season: Int, number: Int)?
        if case .episode(_, let season, let number) = progress.target {
            episode = (season, number)
        } else {
            episode = nil
        }

        let fraction: Double
        if progress.durationSeconds > 0 {
            fraction = progress.progressFraction
        } else {
            fraction = 0
        }

        return TonightPick(
            id: "finish:\(progress.target.id)",
            kind: kind,
            title: title,
            progress: fraction,
            positionSeconds: progress.positionSeconds,
            durationSeconds: progress.durationSeconds,
            episodeSeason: episode?.season,
            episodeNumber: episode?.number
        )
    }

    private static func nextEpisodePick(for item: NextUpItem) -> TonightPick {
        TonightPick(
            id: "next:\(item.id)",
            kind: .nextEpisode,
            title: item.series,
            episodeSeason: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            episodeName: item.episodeName,
            stillPath: item.stillPath,
            lastWatchedSeason: item.lastWatchedSeason,
            lastWatchedEpisode: item.lastWatchedEpisode,
            lastWatchedEpisodeName: item.lastWatchedEpisodeName,
            lastWatchedAt: item.lastWatchedAt
        )
    }

    private static func newToYouPick(for title: Title, reason: String?) -> TonightPick {
        let key = TitleIdentity(title: title).key
        return TonightPick(
            id: "new:\(key)",
            kind: .newToYou,
            title: title,
            recommendationReason: reason
        )
    }

    private static func offlineFinishPick(
        download: DownloadItem,
        progress: WatchProgress,
        title: Title
    ) -> TonightPick {
        var pick = makeFinishPick(for: progress, title: title)
        pick.downloadID = download.id
        pick.isOffline = true
        return pick
    }

    private static func offlineNextPick(download: DownloadItem, item: NextUpItem) -> TonightPick {
        var pick = nextEpisodePick(for: item)
        pick.downloadID = download.id
        pick.isOffline = true
        return pick
    }

    // MARK: - Helpers

    private static func titleLookup(_ input: TonightThreeInput) -> [String: Title] {
        var lookup: [String: Title] = [:]
        for (id, title) in input.resolvedTitles { lookup[id] = title }
        for item in input.profileState.library where lookup[item.title.id] == nil {
            lookup[item.title.id] = item.title
        }
        for title in input.profileState.watchedTitles where lookup[title.id] == nil {
            lookup[title.id] = title
        }
        for feedback in input.profileState.recommendations.feedback {
            if let title = feedback.title, lookup[title.id] == nil {
                lookup[title.id] = title
            }
        }
        for item in input.nextUp where lookup[item.series.id] == nil {
            lookup[item.series.id] = item.series
        }
        for ranked in input.recommendations where lookup[ranked.title.id] == nil {
            lookup[ranked.title.id] = ranked.title
        }
        for title in input.discovery where lookup[title.id] == nil {
            lookup[title.id] = title
        }
        return lookup
    }

    /// True when one of the completed Downloads covers this Watch Progress target.
    static func isDownloaded(_ progress: WatchProgress, downloads: [DownloadItem]) -> Bool {
        downloads.contains { $0.state == .completed && matches(progress, download: $0) }
    }

    static func matches(_ progress: WatchProgress, download: DownloadItem) -> Bool {
        guard progress.target.titleID == download.titleID else { return false }
        switch progress.target {
        case .title:
            return download.episodeID == nil
        case .episode(_, let season, let number):
            guard let parsed = parseEpisodeID(download.episodeID) else {
                return false
            }
            return parsed.season == season && parsed.episode == number
        }
    }

    private static func nextUpItem(matching download: DownloadItem, in items: [NextUpItem]) -> NextUpItem? {
        guard let parsed = parseEpisodeID(download.episodeID) else {
            return nil
        }
        return items.first { item in
            item.series.id == download.titleID
                && item.seasonNumber == parsed.season
                && item.episodeNumber == parsed.episode
        }
    }

    private static func resolveDownloadTitle(_ download: DownloadItem, lookup: [String: Title]) -> Title {
        if let known = lookup[download.titleID] { return known }
        let parsed = parseEpisodeID(download.episodeID)
        let kind: TitleKind = parsed == nil ? .movie : .series
        return Title(
            tmdbID: tmdbID(from: download.titleID) ?? 0,
            name: baseTitleName(from: download.displayName),
            kind: kind
        )
    }

    private static func parseEpisodeID(_ raw: String?) -> (season: Int, episode: Int)? {
        guard let raw else { return nil }
        for part in raw.split(separator: ":") {
            let lowered = part.lowercased()
            guard lowered.hasPrefix("s"), let eIndex = lowered.firstIndex(of: "e") else { continue }
            let seasonPart = lowered[lowered.index(after: lowered.startIndex)..<eIndex]
            let episodePart = lowered[lowered.index(after: eIndex)...]
            if let season = Int(seasonPart), let episode = Int(episodePart) {
                return (season, episode)
            }
        }
        return nil
    }

    private static func tmdbID(from titleID: String) -> Int? {
        let parts = titleID.split(separator: ":")
        guard parts.count >= 2, parts[0].lowercased() == "tmdb" else { return nil }
        return Int(parts[1])
    }

    private static func baseTitleName(from displayName: String) -> String {
        if let range = displayName.range(of: " · S") {
            return String(displayName[..<range.lowerBound])
        }
        if let range = displayName.range(of: " – ") {
            return String(displayName[..<range.lowerBound])
        }
        return displayName
    }
}
