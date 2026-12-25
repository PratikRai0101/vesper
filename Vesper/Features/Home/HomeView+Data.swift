import SwiftUI

extension HomeView {
    // MARK: - Data loading

    var stremioKey: String {
        manager.addons.map { addon in
            let catalogs = addon.catalogs
                .map { "\($0.type):\($0.id):\($0.name ?? "")" }
                .joined(separator: ",")
            return "\(addon.id)|\(addon.manifestURL.absoluteString)|\(addon.isEnabled)|\(catalogs)"
        }
        .joined(separator: ";")
    }

    func loadRecommendations(force: Bool) async {
        let settings = manager.settings
        await recommendations.load(
            profileID: manager.activeProfileID,
            state: manager.activeProfileState,
            service: container.recommendationService,
            tmdbKey: settings.tmdbAPIKey,
            tmdbBaseURL: container.tmdbClient.baseURL.absoluteString,
            force: force
        )
    }

    func refreshAll() async {
        await feedLoader.refresh()
        guard !Task.isCancelled else { return }
        homeFeedLoadedOnce = true
        await stremioLoader.load(addons: manager.addons, client: container.stremioClient)
        await loadRecommendations(force: true)
        await loadContinueWatching()
        guard !Task.isCancelled else { return }
        router.tonight.startOver()
        rebuildPlan()
    }

    func monitorConnectivity() async {
        isConnected = container.p2pGuard.currentSnapshot().isConnected
        if !isConnected, !router.hasCheckedConnection {
            // Right after launch the network may not have reported yet.
            isConnected = true
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            isConnected = container.p2pGuard.currentSnapshot().isConnected
        }
        router.hasCheckedConnection = true
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            let connected = container.p2pGuard.currentSnapshot().isConnected
            if connected != isConnected {
                isConnected = connected
            }
        }
    }

    func loadContinueWatching() async {
        let unfinished = manager.watchProgress.filter { item in
            !item.isCompleted && (item.positionSeconds > 0 || item.durationSeconds > 0)
        }
        guard manager.activeProfileID != nil, !unfinished.isEmpty else {
            continueItems = []
            continueLoadedOnce = true
            return
        }

        var known: [String: Title] = [:]
        for title in manager.activeProfileState.watchedTitles {
            known[title.id] = title
        }
        for item in manager.library {
            known[item.title.id] = item.title
        }

        var entries: [ContinueWatchingEntry] = []
        for item in unfinished.prefix(12) {
            guard let title = await resolveTitle(for: item.target, known: known) else { continue }
            known[title.id] = title
            let tag: String?
            if case .episode(_, let season, let episode) = item.target {
                tag = "S\(season) · E\(episode)"
            } else {
                tag = nil
            }
            entries.append(
                ContinueWatchingEntry(progress: item, title: title, episodeTag: tag)
            )
        }
        guard !Task.isCancelled else { return }
        continueItems = entries
        continueLoadedOnce = true
    }

    func resolveTitle(for target: WatchTarget, known: [String: Title]) async -> Title? {
        let titleID = target.titleID
        if let existing = known[titleID] {
            return existing
        }
        guard let tmdbID = AppContainer.tmdbID(from: titleID), !tmdbKey.isEmpty else {
            return nil
        }
        let client = container.tmdbClient
        let isEpisode: Bool
        if case .episode = target {
            isEpisode = true
        } else {
            isEpisode = false
        }
        if let details = try? await client.titleDetails(
            tmdbID: tmdbID,
            kind: isEpisode ? .series : .movie
        ) {
            return details.title
        }
        if !isEpisode,
           let details = try? await client.titleDetails(tmdbID: tmdbID, kind: .series) {
            return details.title
        }
        return nil
    }

    func resolvePlayableTitle(_ title: Title) async -> Title {
        let imdbID = title.externalIDs.imdbID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let imdbID, !imdbID.isEmpty { return title }
        guard !tmdbKey.isEmpty, title.tmdbID > 0 else { return title }
        let client = container.tmdbClient
        let details = await AppContainer.value(within: 4) {
            try? await client.titleDetails(tmdbID: title.tmdbID, kind: title.kind)
        }
        return details??.title ?? title
    }

    // MARK: - Plan rebuilding

    func rebuildPlan() {
        let state = manager.activeProfileState
        var resolved: [String: Title] = [:]
        for entry in continueItems {
            resolved[entry.title.id] = entry.title
        }
        let downloads = container.downloadManager.downloads
        let input = TonightThreeInput(
            profileState: state,
            resolvedTitles: resolved,
            nextUp: recommendations.nextUp,
            recommendations: recommendations.rankedPool,
            discovery: discoveryTitles,
            completedDownloads: downloads,
            now: Date()
        )

        let plan = TonightThreePlanner.plan(input)
        router.tonight.update(
            plan: plan,
            finishedKeys: TonightThreePlanner.finishedKeys(input),
            profileID: manager.activeProfileID,
            day: recommendations.cached?.dayStamp,
            isComplete: hasLoadedEverything
        )
        let newDeck = deck ?? TonightThreeDeck(plan: plan)
        if let selectedPickID,
           newDeck.current.contains(where: { $0.id == selectedPickID }) {
            // Keep the selected card across data refreshes.
        } else {
            selectedPickID = newDeck.current.first?.id
        }

        offlinePicks = TonightThreePlanner.offlinePicks(input)
        if let selectedOfflinePickID,
           offlinePicks.contains(where: { $0.id == selectedOfflinePickID }) {
            // Keep the offline selection.
        } else {
            selectedOfflinePickID = offlinePicks.first?.id
        }

        offlineWaiting = continueItems.filter { entry in
            !TonightThreePlanner.isDownloaded(entry.progress, downloads: downloads)
        }

        let logoURLs = Set(
            (newDeck.current + newDeck.remaining).compactMap {
                TMDBImageURL.logo($0.title.logoPath, size: "w200")
            } + offlinePicks.compactMap {
                TMDBImageURL.logo($0.title.logoPath, size: "w200")
            }
        )
        if !logoURLs.isEmpty {
            VesperImageCache.shared.prefetch(urls: Array(logoURLs))
        }
    }

    func openStremioPreview(_ preview: StremioMetaPreview, shelf: StremioCatalogShelf) {
        guard stremioResolvingID == nil else { return }
        stremioResolvingID = preview.id
        Task {
            defer { stremioResolvingID = nil }
            let outcome = await stremioLoader.resolvePreview(
                preview,
                shelf: shelf,
                container: container
            )
            guard !Task.isCancelled else { return }
            switch outcome {
            case .title(let title):
                router.push(title)
            case .message(let message):
                if !message.isEmpty {
                    stremioAlertMessage = message
                }
            }
        }
    }
}
