import SwiftUI

extension TitleDetailView {
    // MARK: - Details loading

    func loadInitialDetails() async {
        if let loader, loader.title.id == title.id, loader.title.kind == title.kind {
            await loader.loadIfNeeded()
            return
        }
        loader?.cancel()
        if let existing = streamsLoader, existing.title.id != title.id {
            existing.cancel()
            streamsLoader = nil
        }
        appliedDetailsVersion = 0
        selectedSeason = nil
        episodes = []
        episodesError = nil
        moreLikeResults = []
        isLoadingMoreLike = true
        moreFromItems = []
        let newLoader = container.makeTitleDetailLoader(for: title)
        loader = newLoader
        await newLoader.loadIfNeeded()
    }

    func applyVersionIfNeeded() async {
        guard let version = loader?.detailsVersion, version > 0,
              version != appliedDetailsVersion,
              let loaded = loader?.details else { return }
        await applyLoadedDetails(loaded)
        if !Task.isCancelled {
            appliedDetailsVersion = version
        }
    }

    func applyLoadedDetails(_ loaded: TitleDetails) async {
        guard loaded.title.kind == .series else { return }
        let seasons = loaded.seasons
        let resumeSeason: Int? = container.profileManager.watchProgress
            .compactMap { item -> Int? in
                guard item.target.titleID == loaded.title.id,
                      !item.isCompleted,
                      item.positionSeconds > 0 else { return nil }
                if case .episode(_, let season, _) = item.target {
                    return season
                }
                return nil
            }
            .first
        // A Cinemeta → TMDB upgrade must not undo a season the viewer picked.
        let keptSeason = selectedSeason
            .flatMap { number in seasons.first(where: { $0.seasonNumber == number }) }
        let preferred = keptSeason ?? (resumeSeason ?? nextUpSeason(titleID: loaded.title.id, seasons: seasons))
            .flatMap { number in seasons.first(where: { $0.seasonNumber == number }) }
            ?? seasons.first(where: { $0.seasonNumber > 0 })
            ?? seasons.first
        if let preferred {
            selectedSeason = preferred.seasonNumber
            await loadEpisodes(
                season: preferred.seasonNumber,
                tmdbID: loaded.title.tmdbID
            )
        }
    }

    func loadEpisodes(season: Int, tmdbID: Int) async {
        episodeLoadGeneration += 1
        let generation = episodeLoadGeneration
        isLoadingEpisodes = true
        episodesError = nil
        defer {
            if generation == episodeLoadGeneration {
                isLoadingEpisodes = false
            }
        }

        do {
            let loaded: [Episode]
            if usingCinemetaFallback || tmdbKeyEmpty || tmdbID <= 0 {
                loaded = try await loadCinemetaEpisodes(season: season)
            } else {
                do {
                    loaded = try await container.tmdbClient.seasonEpisodes(
                        tmdbID: tmdbID,
                        seasonNumber: season
                    )
                } catch let tmdbError {
                    guard !Task.isCancelled else { throw tmdbError }
                    let fallback: [Episode]?
                    do {
                        fallback = try await loadCinemetaEpisodesIfPossible(season: season)
                    } catch {
                        throw tmdbError
                    }
                    guard let fallback, !fallback.isEmpty else { throw tmdbError }
                    loaded = fallback
                }
            }
            guard !Task.isCancelled, generation == episodeLoadGeneration else { return }
            episodes = loaded
            episodesError = nil
        } catch {
            guard !Task.isCancelled, generation == episodeLoadGeneration else { return }
            episodes = []
            episodesError = error.localizedDescription
        }
    }

    func loadCinemetaEpisodesIfPossible(season: Int) async throws -> [Episode]? {
        let rawIMDb = (currentTitle.externalIDs.imdbID ?? title.externalIDs.imdbID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let imdbID = rawIMDb, !imdbID.isEmpty else { return nil }
        var targetTitle = currentTitle
        targetTitle.externalIDs.imdbID = imdbID
        return try await container.cinemetaClient.seasonEpisodes(
            for: targetTitle,
            seasonNumber: season
        )
    }

    func loadCinemetaEpisodes(season: Int) async throws -> [Episode] {
        guard let loaded = try await loadCinemetaEpisodesIfPossible(season: season) else {
            throw CinemetaFallbackError.missingIMDbID
        }
        return loaded
    }

    func selectSeason(_ seasonNumber: Int) {
        guard selectedSeason != seasonNumber else { return }
        selectedSeason = seasonNumber
        episodes = []
        episodesError = nil
        Task {
            await loadEpisodes(season: seasonNumber, tmdbID: currentTitle.tmdbID)
        }
    }

    func lastCompletedEpisode(titleID: String) -> (season: Int, episode: Int)? {
        container.profileManager.watchProgress
            .compactMap { item -> (season: Int, episode: Int)? in
                guard item.target.titleID == titleID, item.isCompleted,
                      case .episode(_, let season, let episode) = item.target,
                      season > 0 else { return nil }
                return (season, episode)
            }
            .max { $0 < $1 }
    }

    func nextUpSeason(titleID: String, seasons: [SeasonSummary]) -> Int? {
        guard let last = lastCompletedEpisode(titleID: titleID) else { return nil }
        let isSeasonFinished = seasons
            .first { $0.seasonNumber == last.season }?
            .episodeCount
            .map { $0 > 0 && last.episode >= $0 } ?? false
        if isSeasonFinished, seasons.contains(where: { $0.seasonNumber == last.season + 1 }) {
            return last.season + 1
        }
        return last.season
    }

    func episodeProgress(for episode: Episode) -> WatchProgress? {
        let target = WatchTarget.episode(
            titleID: currentTitle.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber
        )
        return titleWatchProgress.first { $0.target == target }
    }

    func nextEpisode(after episode: Episode?) -> Episode? {
        guard let episode else { return nil }
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }),
              index + 1 < episodes.count else {
            return nil
        }
        return episodes[index + 1]
    }

}
