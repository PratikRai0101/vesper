import Foundation

/// What a Play button outside the Title page starts.
struct PlayTarget: Equatable {
    /// Nil for movies.
    var episode: Episode?
    var nextEpisode: Episode?
}

/// Finds the Episode of a series that Play should start.
struct PlayTargetFinder {
    let titleID: String
    /// Newest first.
    let watchProgress: [WatchProgress]
    /// The Episodes of a season; empty when unknown.
    let episodes: (_ season: Int) async -> [Episode]

    /// Without a given Episode that is, like on the Title page: the one in
    /// progress, the one after the last watched, or the first. Nil when no
    /// further Episode is known to have aired.
    func find(_ wanted: (season: Int, number: Int)? = nil, now: Date = Date()) async -> PlayTarget? {
        if let wanted = wanted ?? inProgress {
            return await target(season: wanted.season, number: wanted.number)
        }
        guard let last = lastWatched else { return await target(season: 1, number: 1) }
        guard let next = await target(season: last.season, number: last.number).nextEpisode else {
            return nil
        }
        if let airs = LibraryIntelligence.parseDay(next.airDate), airs > now { return nil }
        return await target(season: next.seasonNumber, number: next.episodeNumber)
    }

    private func target(season: Int, number: Int) async -> PlayTarget {
        let all = await episodes(season)
        // Playing needs only the numbers, so it works without a list too.
        let episode = all.first { $0.episodeNumber == number } ?? Episode(
            titleID: titleID,
            seasonNumber: season,
            episodeNumber: number,
            name: "Episode \(number)"
        )
        if let next = all.first(where: { $0.episodeNumber > number }) {
            return PlayTarget(episode: episode, nextEpisode: next)
        }
        // Specials don't lead into the first season.
        guard season > 0, !all.isEmpty else { return PlayTarget(episode: episode) }
        return PlayTarget(episode: episode, nextEpisode: await episodes(season + 1).first)
    }

    private var inProgress: (season: Int, number: Int)? {
        for item in watchProgress where !item.isCompleted && item.positionSeconds > 0 {
            if case .episode(titleID, let season, let number) = item.target { return (season, number) }
        }
        return nil
    }

    /// The furthest one, ignoring specials.
    private var lastWatched: (season: Int, number: Int)? {
        watchProgress.compactMap { item -> (season: Int, number: Int)? in
            guard item.isCompleted, case .episode(titleID, let season, let number) = item.target,
                  season > 0 else { return nil }
            return (season, number)
        }
        .max { $0 < $1 }
    }
}

extension AppContainer {
    /// Nil when there is nothing further to play.
    func playTarget(
        for title: Title,
        episode: (season: Int, number: Int)? = nil
    ) async -> PlayTarget? {
        guard title.kind == .series else { return PlayTarget() }
        return await PlayTargetFinder(
            titleID: title.id,
            watchProgress: profileManager.watchProgress,
            episodes: { await self.episodes(of: title, season: $0) }
        )
        .find(episode)
    }

    private func episodes(of title: Title, season: Int) async -> [Episode] {
        if let last = title.numberOfSeasons, season > last { return [] }
        let tmdb = tmdbClient
        let cinemeta = cinemetaClient
        let usesTMDB = title.tmdbID > 0 && !profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Names and the next Episode are nice to have; don't hold Play up.
        return await Self.value(within: 4) {
            if usesTMDB,
               let found = try? await tmdb.seasonEpisodes(tmdbID: title.tmdbID, seasonNumber: season),
               !found.isEmpty {
                return found
            }
            return (try? await cinemeta.seasonEpisodes(for: title, seasonNumber: season)) ?? []
        } ?? []
    }

    /// The operation's result, or nil if it takes longer.
    nonisolated static func value<T: Sendable>(
        within seconds: TimeInterval,
        _ operation: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }
}
