import SwiftUI

extension HomeView {
    // MARK: - Actions

    func toggleLibrary(_ title: Title) {
        Task {
            if manager.library.contains(where: { $0.title.id == title.id }) {
                try? await manager.removeFromLibrary(titleID: title.id)
            } else {
                _ = try? await manager.addToLibrary(title)
            }
        }
    }

    func play(_ pick: TonightPick) {
        if pick.isOffline {
            playOffline(pick)
            return
        }
        var episode: (season: Int, number: Int)?
        if let season = pick.episodeSeason, let number = pick.episodeNumber {
            episode = (season, number)
        }
        play(pick.title, id: pick.id, episode: episode)
    }

    func playOffline(_ pick: TonightPick) {
        guard let downloadID = pick.downloadID,
              let item = container.downloadManager.downloads.first(where: { $0.id == downloadID }) else {
            return
        }
        Task {
            _ = await container.playOfflineDownload(item)
        }
    }

    func playContinue(_ entry: ContinueWatchingEntry, fromBeginning: Bool = false) {
        var episode: (season: Int, number: Int)?
        if case .episode(_, let season, let number) = entry.progress.target {
            episode = (season, number)
        }
        play(entry.title, id: entry.id, episode: episode, fromBeginning: fromBeginning)
    }

    /// Starts playing with the Stream used before, or asks for one when there
    /// is none. Tapping again while it is looking stops it.
    func play(
        _ title: Title,
        id: String,
        episode: (season: Int, number: Int)? = nil,
        fromBeginning: Bool = false
    ) {
        let isRepeatedTap = startingID == id
        cancelStart()
        guard !isRepeatedTap else { return }
        startingID = id
        startTask = Task {
            let resolved = await resolvePlayableTitle(title)
            let target = await container.playTarget(for: resolved, episode: episode)
            guard !Task.isCancelled else { return }
            guard let target else {
                startingID = nil
                router.push(resolved)
                return
            }
            let start = await container.prepareStreamStart(
                title: resolved,
                episode: target.episode
            )
            guard !Task.isCancelled else { return }
            startingID = nil
            switch start.outcome {
            case .autoPlay(let stream, let available):
                // Its own task, so leaving Home can't interrupt it.
                Task {
                    await container.startPlayback(
                        title: resolved,
                        episode: target.episode,
                        nextEpisode: target.nextEpisode,
                        initialStream: stream,
                        availableStreams: available,
                        search: start.search,
                        fromBeginning: fromBeginning
                    )
                }
            case .openPicker(let message):
                openPicker(
                    StreamPickerContext(
                        title: resolved,
                        episode: target.episode,
                        nextEpisode: target.nextEpisode,
                        purpose: .play,
                        initialMessage: message,
                        fromBeginning: fromBeginning
                    )
                )
            }
        }
    }

    func chooseAnotherStream(_ entry: ContinueWatchingEntry) {
        cancelStart()
        startingID = entry.id
        let title = entry.title
        var episode: (season: Int, number: Int)?
        if case .episode(_, let season, let number) = entry.progress.target {
            episode = (season, number)
        }
        startTask = Task {
            let resolved = await resolvePlayableTitle(title)
            let target = await container.playTarget(for: resolved, episode: episode)
            guard !Task.isCancelled else { return }
            startingID = nil
            guard let target else {
                router.push(resolved)
                return
            }
            openPicker(
                StreamPickerContext(
                    title: resolved,
                    episode: target.episode,
                    nextEpisode: target.nextEpisode,
                    purpose: .play
                )
            )
        }
    }

    func cancelStart() {
        startTask?.cancel()
        startTask = nil
        startingID = nil
    }

    func openPicker(_ context: StreamPickerContext) {
        pickerLoader?.cancel()
        let loader = TitleStreamsLoader(
            container: container,
            title: context.title,
            episode: context.episode
        )
        pickerLoader = loader
        pickerContext = context
        loader.startIfNeeded()
    }

    func closePicker() {
        pickerLoader?.cancel()
        pickerLoader = nil
        pickerContext = nil
    }

    func startFromOverlay(
        context: StreamPickerContext,
        stream: RankedStream,
        available: [RankedStream]
    ) {
        closePicker()
        Task {
            await container.startPlayback(
                title: context.title,
                episode: context.episode,
                nextEpisode: context.nextEpisode,
                initialStream: stream,
                availableStreams: available,
                fromBeginning: context.fromBeginning
            )
        }
    }

    func showThreeOthers() {
        guard var updated = deck, updated.showThreeOthers() else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) {
            router.tonight.deck = updated
            selectedPickID = updated.current.first?.id
        }
    }

    func openHoldMenu(_ entry: ContinueWatchingEntry) {
        router.modalOverlayActive = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            holdEntry = entry
        }
    }

    func closeHoldMenu() {
        router.modalOverlayActive = false
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            holdEntry = nil
        }
    }
}
