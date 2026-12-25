import SwiftUI

extension TitleDetailView {
    // MARK: - Stream loader

    func syncStreamsLoader() {
        let current = currentTitle
        let episode: Episode? = current.kind == .series ? mainEpisode : nil
        if current.kind == .series && episode == nil { return }
        if let existing = streamsLoader,
           existing.title.id == current.id,
           existing.title.externalIDs.imdbID == current.externalIDs.imdbID,
           existing.episode?.id == episode?.id {
            existing.startIfNeeded()
            return
        }
        streamsLoader?.cancel()
        let created = TitleStreamsLoader(container: container, title: current, episode: episode)
        streamsLoader = created
        created.startIfNeeded()
    }

    func loaderForPicker(title: Title, episode: Episode?) -> TitleStreamsLoader {
        if let existing = streamsLoader,
           existing.title.id == title.id,
           existing.title.externalIDs.imdbID == title.externalIDs.imdbID,
           existing.episode?.id == episode?.id {
            existing.startIfNeeded()
            return existing
        }
        let created = TitleStreamsLoader(container: container, title: title, episode: episode)
        created.startIfNeeded()
        return created
    }

    func streamsLoaderForPlay(title: Title, episode: Episode?) -> TitleStreamsLoader {
        let isPageEpisode = title.kind == .movie
            ? episode == nil
            : episode?.id == mainEpisode?.id
        if isPageEpisode {
            if let existing = streamsLoader,
               existing.title.id == title.id,
               existing.title.externalIDs.imdbID == title.externalIDs.imdbID,
               existing.episode?.id == episode?.id {
                existing.startIfNeeded()
                return existing
            }
            streamsLoader?.cancel()
            let created = TitleStreamsLoader(container: container, title: title, episode: episode)
            streamsLoader = created
            created.startIfNeeded()
            return created
        }
        let created = TitleStreamsLoader(container: container, title: title, episode: episode)
        created.startIfNeeded()
        return created
    }

    // MARK: - Playback & actions

    func playPrimary() {
        if currentTitle.kind == .movie {
            beginPlay(episode: nil)
            return
        }
        guard !episodes.isEmpty else {
            if isLoadingEpisodes {
                noticeMessage = "Episodes are still loading. Try again in a moment."
            } else if let episodesError {
                noticeMessage = episodesError
            } else if usingCinemetaFallback {
                noticeMessage = "No Episodes are available for this season."
            } else if detailsError != nil || tmdbKeyEmpty {
                noticeMessage = "Add your TMDB API key in Settings to load Seasons & Episodes for this Series."
            } else {
                noticeMessage = "No Episodes are available for this season."
            }
            return
        }
        beginPlay(episode: mainEpisode)
    }

    func beginPlay(episode: Episode?) {
        noticeMessage = nil
        cancelPlayTask()
        let targetTitle = currentTitle
        let targetEpisode = episode
        let following = nextEpisode(after: episode)
        let loader = streamsLoaderForPlay(title: targetTitle, episode: targetEpisode)
        isAggregating = true

        playTask = Task { @MainActor in
            let remembered = container.profileManager.rememberedStream(
                for: targetTitle,
                episode: targetEpisode
            )
            // The Stream used last that is already known starts at once.
            if let remembered, remembered.episodeID == targetEpisode?.id,
               let torrent = remembered.torrent,
               let saved = container.rankStreams([torrent]).first,
               saved.isAllowed, !saved.opensWebPage {
                isAggregating = false
                let combined = Self.deduplicatedRanked(loader.ranked + [saved])
                launchPlayback(
                    title: targetTitle,
                    episode: targetEpisode,
                    nextEpisode: following,
                    stream: saved,
                    available: combined,
                    lateLoader: loader
                )
                return
            }

            await loader.waitUntilPlayableOrFinished()
            guard !Task.isCancelled else { return }
            let summary = TitlePlaybackPlanner.summary(
                ranked: loader.ranked,
                remembered: remembered,
                episodeID: targetEpisode?.id,
                isFinished: loader.isFinished,
                pendingSources: loader.pendingSourceCount
            )
            isAggregating = false
            if summary.canPlay, let stream = summary.stream {
                launchPlayback(
                    title: targetTitle,
                    episode: targetEpisode,
                    nextEpisode: following,
                    stream: stream,
                    available: loader.ranked,
                    lateLoader: loader
                )
            } else {
                openStreamPage(
                    episode: targetEpisode,
                    purpose: .play,
                    resumesOnVPN: TitlePlaybackPlanner.vpnRequired(loader.ranked),
                    loaderOverride: loader
                )
            }
        }
    }

    func launchPlayback(
        title: Title,
        episode: Episode?,
        nextEpisode: Episode?,
        stream: RankedStream,
        available: [RankedStream],
        lateLoader: TitleStreamsLoader?
    ) {
        let loader = lateLoader
        Task { @MainActor in
            await container.startPlayback(
                title: title,
                episode: episode,
                nextEpisode: nextEpisode,
                initialStream: stream,
                availableStreams: available
            )
            if let loader, !loader.isFinished, let controller = container.activePlayerController {
                offerLateStreams(from: loader, to: controller)
            }
        }
    }

    /// Late sources still arriving are offered to the player's Stream list.
    func offerLateStreams(from loader: TitleStreamsLoader, to controller: PlayerController) {
        Task { @MainActor in
            var lastSignature = ""
            while !Task.isCancelled, !controller.isClosed, !loader.isFinished {
                let signature = loader.ranked.map(\.stream.id).joined(separator: ",")
                if !loader.ranked.isEmpty, signature != lastSignature {
                    lastSignature = signature
                    controller.offerStreams(loader.ranked)
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if !controller.isClosed, !loader.ranked.isEmpty {
                controller.offerStreams(loader.ranked)
            }
        }
    }

    func cancelPlayTask() {
        playTask?.cancel()
        playTask = nil
        isAggregating = false
    }

    func openChangeStream() {
        if currentTitle.kind == .series, mainEpisode == nil {
            playPrimary()
            return
        }
        openStreamPage(episode: mainEpisode, purpose: .play)
    }

    func openDownloadPicker() {
        if let film = blenderFilm,
           container.blenderStudioSource.immediateFileList(for: film)?.downloadEnabled == false {
            noticeMessage = "This one is play only. There’s no download for it."
            return
        }
        if currentTitle.kind == .series {
            guard let episode = mainEpisode else {
                playPrimary()
                return
            }
            openStreamPage(episode: episode, purpose: .download)
        } else {
            openStreamPage(episode: nil, purpose: .download)
        }
    }

    func openDownloadPicker(episode: Episode) {
        openStreamPage(episode: episode, purpose: .download)
    }

    func openStreamPage(
        episode: Episode?,
        purpose: StreamPickerPurpose,
        resumesOnVPN: Bool = false,
        loaderOverride: TitleStreamsLoader? = nil
    ) {
        cancelPlayTask()
        let targetTitle = currentTitle
        let targetLoader = loaderOverride ?? loaderForPicker(title: targetTitle, episode: episode)
        let context = StreamPickerContext(
            title: targetTitle,
            episode: episode,
            nextEpisode: nextEpisode(after: episode),
            purpose: purpose,
            resumesPlaybackOnVPN: resumesOnVPN
        )
        pickerOwnsLoader = !(targetLoader === streamsLoader)
        pickerLoader = targetLoader
        pickerContext = context
    }

    func closePicker(cancelOwned: Bool) {
        if cancelOwned, pickerOwnsLoader {
            pickerLoader?.cancel()
        }
        pickerContext = nil
        pickerLoader = nil
        pickerOwnsLoader = false
    }

    func startFromPicker(
        context: StreamPickerContext,
        loader: TitleStreamsLoader,
        stream: RankedStream,
        available: [RankedStream]
    ) {
        let lateLoader = loader.isFinished ? nil : loader
        closePicker(cancelOwned: false)
        Task { @MainActor in
            await container.startPlayback(
                title: context.title,
                episode: context.episode,
                nextEpisode: context.nextEpisode,
                initialStream: stream,
                availableStreams: available,
                fromBeginning: context.fromBeginning
            )
            if let lateLoader, !lateLoader.isFinished,
               let controller = container.activePlayerController {
                offerLateStreams(from: lateLoader, to: controller)
            }
        }
    }

    func openTrailer() {
        guard let key = trailerKey else { return }
        trailerItem = TrailerPresentation(key: key, title: currentTitle.name)
    }

    func toggleLibrary() {
        guard !libraryBusy else { return }
        let currentlyInLibrary = isInLibrary
        let targetTitle = currentTitle
        libraryBusy = true
        Task {
            do {
                if currentlyInLibrary {
                    try await container.profileManager.removeFromLibrary(titleID: targetTitle.id)
                } else {
                    _ = try await container.profileManager.addToLibrary(targetTitle)
                }
            } catch {
                noticeMessage = error.localizedDescription
            }
            libraryBusy = false
        }
    }

    func toggleFeedback(_ kind: RecommendationFeedbackKind) {
        guard !feedbackBusy else { return }
        feedbackBusy = true
        let targetTitle = currentTitle
        let identity = TitleIdentity(title: targetTitle)
        let currentlySelected = currentFeedback == kind
        Task {
            if currentlySelected {
                try? await container.profileManager.clearRecommendationFeedback(for: identity)
            } else {
                _ = try? await container.profileManager.setRecommendationFeedback(kind, for: targetTitle)
            }
            feedbackBusy = false
        }
    }

    func markEpisodeWatched(_ episode: Episode) {
        let targetTitle = currentTitle
        Task {
            try? await EpisodeWatchActions.markWatched(
                episode: episode,
                title: targetTitle,
                in: container.profileManager
            )
        }
    }

    func markEpisodeUnwatched(_ episode: Episode) {
        let targetTitle = currentTitle
        Task {
            try? await EpisodeWatchActions.markUnwatched(
                episode: episode,
                title: targetTitle,
                in: container.profileManager
            )
        }
    }

    static func deduplicatedRanked(_ ranked: [RankedStream]) -> [RankedStream] {
        var seen = Set<String>()
        return ranked.filter {
            seen.insert(StreamRanker.deduplicationKey(for: $0.stream)).inserted
        }
    }

}
