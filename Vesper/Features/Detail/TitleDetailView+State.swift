import SwiftUI

extension TitleDetailView {
    // MARK: - Loader state

    var details: TitleDetails? { loader?.details }
    var isLoadingDetails: Bool { loader?.isLoadingDetails ?? false }
    var usingCinemetaFallback: Bool { loader?.usingCinemetaFallback ?? false }
    var detailsError: String? { loader?.detailsError }

    // MARK: - Derived state

    var currentTitle: Title {
        details?.title ?? title
    }

    var tmdbKeyEmpty: Bool {
        container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    var isInLibrary: Bool {
        container.profileManager.library.contains { $0.title.id == currentTitle.id }
    }

    var currentFeedback: RecommendationFeedbackKind? {
        container.profileManager.recommendationState
            .feedback(for: TitleIdentity(title: currentTitle))?.kind
    }

    var titleWatchProgress: [WatchProgress] {
        container.profileManager.watchProgress.filter {
            $0.target.titleID == currentTitle.id
        }
    }

    var movieProgress: WatchProgress? {
        titleWatchProgress.first { item in
            guard !item.isCompleted, item.positionSeconds > 0 else { return false }
            if case .title = item.target { return true }
            return false
        }
    }

    var resumeEpisodeTarget: (season: Int, episode: Int)? {
        for item in titleWatchProgress where !item.isCompleted && item.positionSeconds > 0 {
            if case .episode(_, let season, let episode) = item.target {
                return (season, episode)
            }
        }
        return nil
    }

    var primaryEpisode: Episode? {
        guard currentTitle.kind == .series else { return nil }
        if let target = resumeEpisodeTarget,
           let match = episodes.first(where: {
               $0.seasonNumber == target.season && $0.episodeNumber == target.episode
           }) {
            return match
        }
        if let last = lastCompletedEpisode(titleID: currentTitle.id),
           let next = episodes.first(where: {
               ($0.seasonNumber, $0.episodeNumber) > (last.season, last.episode)
           }) {
            return next
        }
        return episodes.first
    }

    /// The Episode the main Play button starts; nil for movies.
    var mainEpisode: Episode? {
        currentTitle.kind == .movie ? nil : (primaryEpisode ?? episodes.first)
    }

    var primaryButtonTitle: String {
        TitleDetailCopy.primaryButtonTitle(
            title: currentTitle,
            episode: mainEpisode,
            movieHasProgress: movieProgress != nil,
            episodeProgress: mainEpisode.flatMap { episodeProgress(for: $0) }
        )
    }

    var trailerKey: String? {
        let raw = details?.trailerYouTubeKey ?? title.trailerYouTubeKey
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    /// Set when this film comes with Vesper and that source is on.
    var blenderFilm: BlenderStudioFilm? {
        guard container.profileManager.settings.blenderStudioEnabled else { return nil }
        return BlenderStudioCatalog.film(matching: currentTitle)
    }

    var moreFromTarget: MoreFromTarget? {
        // A Blender Studio film gets the shelf built from the catalog.
        guard blenderFilm == nil else { return nil }
        return TitleDetailCopy.moreFromTarget(title: currentTitle, details: details)
    }

    var playbackSummary: TitlePlaybackSummary {
        let ep = mainEpisode
        let relevant: TitleStreamsLoader? = streamsLoader.flatMap { loader in
            loader.title.id == currentTitle.id && loader.episode?.id == ep?.id ? loader : nil
        }
        return TitlePlaybackPlanner.summary(
            ranked: relevant?.ranked ?? [],
            remembered: container.profileManager.rememberedStream(for: currentTitle, episode: ep),
            episodeID: ep?.id,
            isFinished: relevant?.isFinished ?? false,
            pendingSources: relevant?.pendingSourceCount ?? 0
        )
    }

    var streamsTaskKey: String {
        let current = currentTitle
        let ep: Episode? = current.kind == .series ? mainEpisode : nil
        return [
            current.id,
            current.kind.rawValue,
            current.externalIDs.imdbID ?? "",
            ep?.id ?? "-"
        ].joined(separator: "|")
    }

    var moreLikeTaskKey: String {
        let current = currentTitle
        let identity = TitleIdentity(title: current)
        let profile = container.profileManager
        let feedback = profile.recommendationState
            .feedback(for: identity)?.kind.rawValue ?? "none"
        return [
            identity.key,
            profile.activeProfileID?.uuidString ?? "none",
            feedback
        ].joined(separator: "|")
    }

    // MARK: - Body

    var seriesEmptyMessage: String? {
        if usingCinemetaFallback && details != nil {
            return "No Episodes are available for this season."
        }
        if detailsError == nil && !tmdbKeyEmpty && details != nil {
            return "No Episodes are available for this season."
        }
        return nil
    }

    var seriesShowsSettingsButton: Bool {
        detailsError != nil || tmdbKeyEmpty
    }

}
