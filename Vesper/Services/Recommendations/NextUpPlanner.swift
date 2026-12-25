import Foundation

/// One Episode as needed by Next Up and airing summaries, with its air date
/// parsed for comparison against an injected `now`.
public struct NextUpEpisode: Codable, Sendable, Hashable {
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var name: String
    public var overview: String
    public var stillPath: String?
    public var airDate: Date?
    public var airDateText: String?

    public var key: String { "s\(seasonNumber)e\(episodeNumber)" }

    public init(
        seasonNumber: Int,
        episodeNumber: Int,
        name: String,
        overview: String = "",
        stillPath: String? = nil,
        airDate: Date? = nil,
        airDateText: String? = nil
    ) {
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.name = name
        self.overview = overview
        self.stillPath = stillPath
        self.airDate = airDate
        self.airDateText = airDateText
    }

    public init(episode: Episode) {
        self.seasonNumber = episode.seasonNumber
        self.episodeNumber = episode.episodeNumber
        self.name = episode.name
        self.overview = episode.overview
        self.stillPath = episode.stillPath
        self.airDate = LibraryIntelligence.parseDay(episode.airDate)
        self.airDateText = episode.airDate
    }
}

/// Pure Next Up planning: given Watch Progress and Episode lists, finds the
/// next aired Episode for each series whose last watched Episode is complete.
/// Handles season rollover and skips unaired Episodes. Season 0 (specials)
/// never participates.
public enum NextUpPlanner {
    public static func nextUp(
        profileState: ProfileState,
        episodesBySeries: [String: [NextUpEpisode]],
        seriesTitles: [String: Title],
        now: Date = Date()
    ) -> [NextUpItem] {
        var snapshots: [String: Title] = [:]
        for item in profileState.library {
            snapshots[TitleIdentity(title: item.title).key] = item.title
        }
        for feedback in profileState.recommendations.feedback {
            if snapshots[feedback.titleKey] == nil, let title = feedback.title {
                snapshots[feedback.titleKey] = title
            }
        }

        var recordsBySeries: [String: [WatchProgress]] = [:]
        for record in profileState.watchProgress {
            guard let identity = TasteSignalBuilder.progressIdentity(
                for: record.target,
                snapshotIndex: snapshots
            ), identity.kind == .series else { continue }
            recordsBySeries[identity.key, default: []].append(record)
        }

        struct Planned {
            let item: NextUpItem
            let activityAt: Date
        }
        var planned: [Planned] = []

        for (seriesKey, records) in recordsBySeries {
            guard let rawEpisodes = episodesBySeries[seriesKey],
                  let seriesTitle = seriesTitles[seriesKey] ?? snapshots[seriesKey] else {
                continue
            }
            // Unique regular-season Episodes ordered by season then episode.
            var unique: [String: NextUpEpisode] = [:]
            for episode in rawEpisodes where episode.seasonNumber >= 1 {
                if let existing = unique[episode.key] {
                    // Prefer the entry that has an air date.
                    if existing.airDate == nil, episode.airDate != nil {
                        unique[episode.key] = episode
                    }
                } else {
                    unique[episode.key] = episode
                }
            }
            let ordered = unique.values.sorted { lhs, rhs in
                if lhs.seasonNumber != rhs.seasonNumber { return lhs.seasonNumber < rhs.seasonNumber }
                return lhs.episodeNumber < rhs.episodeNumber
            }
            guard !ordered.isEmpty else { continue }

            let episodeRecords: [(season: Int, episode: Int, record: WatchProgress)] = records.compactMap { record in
                guard case .episode(_, let season, let episode) = record.target, season >= 1 else { return nil }
                return (season, episode, record)
            }
            guard let last = episodeRecords.max(by: { lhs, rhs in
                if lhs.season != rhs.season { return lhs.season < rhs.season }
                if lhs.episode != rhs.episode { return lhs.episode < rhs.episode }
                return lhs.record.updatedAt < rhs.record.updatedAt
            }) else { continue }

            // The last watched Episode must be complete; an in-progress
            // Episode is already represented by Continue Watching.
            guard last.record.isCompleted else { continue }

            // Next Episode in season/episode order after the last watched one.
            guard let next = ordered.first(where: { episode in
                episode.seasonNumber > last.season || (episode.seasonNumber == last.season && episode.episodeNumber > last.episode)
            }) else { continue }

            // Skip unaired Episodes (unknown air dates are treated as aired).
            if let airDate = next.airDate, airDate > now { continue }

            let identity = TitleIdentity(kind: .series, tmdbID: seriesTitle.tmdbID, imdbID: seriesTitle.imdbID)
            let lastWatchedName = ordered.first(where: {
                $0.seasonNumber == last.season && $0.episodeNumber == last.episode
            })?.name
            let item = NextUpItem(
                identity: identity,
                series: seriesTitle,
                seasonNumber: next.seasonNumber,
                episodeNumber: next.episodeNumber,
                episodeName: next.name,
                episodeOverview: next.overview,
                stillPath: next.stillPath,
                airDateText: next.airDateText,
                lastWatchedSeason: last.season,
                lastWatchedEpisode: last.episode,
                lastWatchedEpisodeName: lastWatchedName,
                lastWatchedAt: last.record.updatedAt
            )
            planned.append(Planned(item: item, activityAt: last.record.updatedAt))
        }

        return planned
            .sorted { lhs, rhs in
                if lhs.activityAt != rhs.activityAt { return lhs.activityAt > rhs.activityAt }
                return lhs.item.identity.key < rhs.item.identity.key
            }
            .map(\.item)
    }

    /// Summarizes aired/unwatched Episodes and the next upcoming air date.
    public static func airingInfo(
        episodes: [NextUpEpisode],
        now: Date = Date(),
        fetchedAt: Date = Date()
    ) -> SeriesAiringInfo {
        let regular = episodes.filter { $0.seasonNumber >= 1 }
        let sorted = regular.sorted { lhs, rhs in
            if lhs.seasonNumber != rhs.seasonNumber { return lhs.seasonNumber < rhs.seasonNumber }
            return lhs.episodeNumber < rhs.episodeNumber
        }
        let aired = sorted.filter { episode in
            guard let airDate = episode.airDate else { return true }
            return airDate <= now
        }
        let upcoming = sorted.first { episode in
            guard let airDate = episode.airDate else { return false }
            return airDate > now
        }
        return SeriesAiringInfo(
            airedEpisodeCount: sorted.isEmpty ? nil : aired.count,
            totalEpisodeCount: sorted.isEmpty ? nil : sorted.count,
            nextEpisodeSeason: upcoming?.seasonNumber,
            nextEpisodeNumber: upcoming?.episodeNumber,
            nextEpisodeAirDate: upcoming?.airDate,
            fetchedAt: fetchedAt
        )
    }
}
