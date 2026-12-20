import SwiftUI

struct HomeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var stremioShelves: [StremioShelf] = []
    @State private var continueItems: [ContinueWatchingEntry] = []

    @State private var isLoadingStremio = false
    /// The banner Title or card whose Stream is being looked for.
    @State private var startingID: String?
    @State private var startTask: Task<Void, Never>?
    @State private var resolvingPreviewID: String?
    @State private var stremioAlertMessage: String?

    @State private var pickerContext: StreamPickerContext?
    @State private var pendingPickerPlayback: PendingPlayback?

    private var loader: HomeFeedLoader {
        container.homeFeedLoader
    }

    // MARK: - Reload keys

    private var tmdbKey: String {
        container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasTMDBKey: Bool { !tmdbKey.isEmpty }

    private var tmdbLoadKey: String {
        "\(tmdbKey)|\(container.profileManager.settings.tmdbBaseURL)"
    }

    private var stremioLoadKey: String {
        container.profileManager.addons.map { addon in
            let catalogs = addon.catalogs
                .map { "\($0.type):\($0.id):\($0.name ?? "")" }
                .joined(separator: ",")
            return "\(addon.id)|\(addon.manifestURL.absoluteString)|\(addon.isEnabled)|\(catalogs)"
        }
        .joined(separator: ";")
    }

    private var continueLoadKey: String {
        let manager = container.profileManager
        let progressPart = manager.watchProgress.map { item in
            "\(item.target.id)|\(item.positionSeconds)|\(item.isCompleted)|\(item.updatedAt.timeIntervalSinceReferenceDate)"
        }
        .joined(separator: ";")
        let libraryPart = manager.library.map { $0.title.id }.joined(separator: ",")
        return "\(manager.activeProfileID?.uuidString ?? "none")|\(tmdbKey)|\(libraryPart)|\(progressPart)"
    }

    // MARK: - Body

    var body: some View {
        let libraryIDs = Set(container.profileManager.library.map { $0.title.id })
        let completedDownloads = container.downloadManager.downloads
            .filter { $0.state == .completed }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
        let hero = displayHeroTitles

        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !hasTMDBKey {
                    tmdbKeyBanner
                        .padding(.horizontal, 24)
                        .padding(.top, 16)
                }

                if let errorMessage = loader.errorMessage {
                    VesperMessageBanner(
                        tone: .error,
                        message: errorMessage,
                        actionTitle: "Retry",
                        action: { Task { await loader.refresh() } }
                    )
                    .padding(.horizontal, 24)
                }

                if loader.showsTMDBUnreachableBanner {
                    VesperMessageBanner(
                        tone: .warning,
                        message: "TMDB unreachable — showing Cinemeta catalog",
                        actionTitle: "Retry",
                        action: { Task { await loader.refresh() } }
                    )
                    .padding(.horizontal, 24)
                }

                if !hero.isEmpty {
                    HeroSpotlightView(
                        titles: hero,
                        libraryIDs: libraryIDs,
                        onPlay: { play($0, id: $0.id) },
                        onDetails: { router.push($0) },
                        onToggleLibrary: { toggleLibrary($0) }
                    )
                }

                VStack(alignment: .leading, spacing: 28) {
                    if let startingID, hero.contains(where: { $0.id == startingID }) {
                        HStack(spacing: 10) {
                            ProgressView().tint(VesperTheme.accent)
                            Text("Finding the best Stream…")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                    }

                    ContinueWatchingRow(
                        entries: continueItems,
                        startingID: startingID,
                        onPlay: { play($0) },
                        onStartFromBeginning: { play($0, fromBeginning: true) },
                        onMarkWatched: { entry in
                            Task { try? await container.profileManager.markWatched(entry.progress) }
                        },
                        onDetails: { router.push($0.title) },
                        onRemove: { entry in removeWatchProgress(entry) }
                    )

                    ForYouShelvesView(startingID: startingID) { item in
                        play(
                            item.series,
                            id: item.id,
                            episode: (item.seasonNumber, item.episodeNumber)
                        )
                    }
                    // Home discovery shelves are inserted directly below
                    // Continue Watching. Keep new rows anchored here.
                    DownloadShelfRow(
                        downloads: completedDownloads,
                        onPlay: { item in
                            Task { _ = await container.playOfflineDownload(item) }
                        }
                    )

                    ForEach(loader.shelfSlots) { slot in
                        Group {
                            if let shelf = slot.shelf {
                                PosterShelfRow(title: shelf.title, titles: shelf.titles) { title in
                                    router.push(title)
                                }
                            } else if loader.loadCycle == 0 || loader.isLoading {
                                HomeShelfLoadingPlaceholder(title: slot.title)
                            }
                        }
                        .task(id: loader.loadCycle) {
                            loader.loadShelfIfNeeded(id: slot.id)
                        }
                    }

                    ForEach(stremioShelves) { shelf in
                        StremioCatalogShelfRow(
                            shelf: shelf,
                            resolvingPreviewID: resolvingPreviewID,
                            onSelect: { preview in openStremioPreview(preview, shelf: shelf) }
                        )
                    }

                    if isLoadingStremio && stremioShelves.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().tint(VesperTheme.textSecondary)
                            Text("Loading Stremio Catalog Addon shelves…")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                    }

                    if showsEmptyState {
                        VesperEmptyState(
                            systemImage: "film.stack",
                            title: "Nothing here yet",
                            message: hasTMDBKey
                                ? "Check your connection and pull to refresh, or install a Stremio Catalog Addon in Sources to discover Streams and shelves."
                                : "Add your free TMDB API key in Settings to unlock discovery & metadata, or install a Stremio Catalog Addon in Sources to see shelves here."
                        )
                        .padding(.top, 8)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: tmdbLoadKey) {
            await loader.loadIfNeeded()
        }
        .task(id: stremioLoadKey) {
            await loadStremioShelves()
        }
        .task(id: continueLoadKey) {
            await loadContinueWatching()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task { await loader.handleForeground() }
        }
        .refreshable {
            await loader.refresh()
            await loadStremioShelves()
            await loadContinueWatching()
        }
        .onDisappear(perform: cancelStart)
        .sheet(item: $pickerContext, onDismiss: launchPendingPickerPlayback) { context in
            StreamPickerSheet(context: context) { stream, available in
                pendingPickerPlayback = PendingPlayback(
                    title: context.title,
                    episode: context.episode,
                    nextEpisode: context.nextEpisode,
                    stream: stream,
                    availableStreams: available,
                    fromBeginning: context.fromBeginning
                )
                pickerContext = nil
            }
        }
        .alert(
            "Stremio Catalog Title",
            isPresented: Binding(
                get: { stremioAlertMessage != nil },
                set: { if !$0 { stremioAlertMessage = nil } }
            )
        ) {
            Button("Open Settings") {
                stremioAlertMessage = nil
                router.open(.settings)
            }
            Button("OK", role: .cancel) {
                stremioAlertMessage = nil
            }
        } message: {
            Text(stremioAlertMessage ?? "")
        }
    }

    // MARK: - Banner & derived state

    private var tmdbKeyBanner: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(VesperTheme.accent.opacity(0.14))
                Image(systemName: "key.horizontal.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(VesperTheme.accent)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 3) {
                Text("Unlock discovery & metadata")
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text("Add your free TMDB API key in Settings to unlock discovery & metadata, including posters, cast, trailers, and Seasons & Episodes. Without a key, Home shows the Cinemeta catalog.")
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("Open Settings") {
                router.open(.settings)
            }
            .buttonStyle(VesperPrimaryButtonStyle())
        }
        .padding(15)
        .background(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private var displayHeroTitles: [Title] {
        if !loader.heroTitles.isEmpty {
            return loader.heroTitles
        }
        var seen = Set<String>()
        var fallback: [Title] = []
        for entry in continueItems where seen.insert(entry.title.id).inserted {
            fallback.append(entry.title)
        }
        for item in container.profileManager.library where seen.insert(item.title.id).inserted {
            fallback.append(item.title)
        }
        return Array(fallback.prefix(5))
    }

    private var showsEmptyState: Bool {
        displayHeroTitles.isEmpty
            && continueItems.isEmpty
            && container.downloadManager.downloads.filter { $0.state == .completed }.isEmpty
            && loader.shelves.isEmpty
            && stremioShelves.isEmpty
            && loader.loadCycle > 0
            && !loader.isLoading
            && !isLoadingStremio
            && loader.errorMessage == nil
    }

    // MARK: - Stremio shelves

    private func loadStremioShelves() async {
        let addons = container.profileManager.addons.filter { addon in
            addon.isEnabled && !addon.catalogs.isEmpty
        }
        guard !addons.isEmpty else {
            stremioShelves = []
            isLoadingStremio = false
            return
        }

        var requests: [(addon: Addon, catalog: AddonCatalog)] = []
        for addon in addons {
            for catalog in addon.catalogs where catalog.type == "movie" || catalog.type == "series" {
                requests.append((addon, catalog))
            }
        }
        requests = Array(requests.prefix(10))
        guard !requests.isEmpty else {
            stremioShelves = []
            isLoadingStremio = false
            return
        }

        isLoadingStremio = true
        let client = container.stremioClient
        let results = await withTaskGroup(of: (Int, StremioShelf?).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask {
                    guard let items = try? await client.fetchCatalog(
                        addon: request.addon,
                        type: request.catalog.type,
                        catalogID: request.catalog.id
                    ) else {
                        return (index, nil)
                    }
                    let previews = Array(items.prefix(20))
                    guard !previews.isEmpty else { return (index, nil) }
                    let shelf = StremioShelf(
                        id: "\(request.addon.id)|\(request.catalog.type)|\(request.catalog.id)",
                        addonName: request.addon.name,
                        catalogName: request.catalog.name ?? request.catalog.id,
                        type: request.catalog.type,
                        items: previews
                    )
                    return (index, shelf)
                }
            }
            var collected: [(Int, StremioShelf?)] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
        guard !Task.isCancelled else { return }
        stremioShelves = results.sorted { $0.0 < $1.0 }.compactMap(\.1)
        isLoadingStremio = false
    }

    private func openStremioPreview(_ preview: StremioMetaPreview, shelf: StremioShelf) {
        guard resolvingPreviewID == nil else { return }
        let rawID = preview.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind: TitleKind = shelf.type == "movie" ? .movie : .series
        let hasKey = hasTMDBKey
        let tmdbClient = container.tmdbClient
        let cinemetaClient = container.cinemetaClient

        enum Resolution {
            case imdb(String)
            case tmdb(Int)
        }

        let resolution: Resolution
        if rawID.hasPrefix("tt") {
            resolution = .imdb(rawID)
        } else if let tmdbID = AppContainer.tmdbID(from: rawID) {
            resolution = .tmdb(tmdbID)
        } else {
            stremioAlertMessage = "This Stremio Catalog entry (\(rawID)) has no IMDb or TMDB ID, so it cannot be mapped to a canonical Title. Install an Addon whose catalog uses IMDb IDs."
            return
        }

        let previewName = preview.name
        resolvingPreviewID = preview.id
        Task {
            defer { resolvingPreviewID = nil }
            let tmdbOperation: @Sendable () async throws -> Title? = {
                guard hasKey else { return nil }
                switch resolution {
                case .imdb(let imdbID):
                    return try await tmdbClient.resolveExternalID(imdbID: imdbID)
                case .tmdb(let tmdbID):
                    return try await tmdbClient.titleDetails(tmdbID: tmdbID, kind: kind).title
                }
            }
            let cinemetaOperation: @Sendable () async throws -> Title? = {
                switch resolution {
                case .imdb(let imdbID):
                    return try await cinemetaClient.titleDetails(imdbID: imdbID, kind: kind)?.title
                case .tmdb(let tmdbID):
                    let probe = Title(tmdbID: tmdbID, name: previewName, kind: kind)
                    return try await cinemetaClient.titleDetails(matching: probe)?.title
                }
            }
            let resolved = await PreviewTitleResolver.resolve(
                hasTMDBKey: hasKey,
                hedgeDelay: 1.0,
                tmdb: tmdbOperation,
                cinemeta: cinemetaOperation
            )
            guard !Task.isCancelled else { return }
            if let title = resolved {
                router.push(title)
            } else {
                stremioAlertMessage = hasKey
                    ? "TMDB and Cinemeta could not resolve \(previewName). Try again when you are online, or search for it instead."
                    : "Cinemeta could not resolve \(previewName). Check your connection, or add your free TMDB API key in Settings."
            }
        }
    }

    // MARK: - Continue Watching

    private func loadContinueWatching() async {
        let manager = container.profileManager
        let unfinished = manager.watchProgress.filter { item in
            !item.isCompleted && (item.positionSeconds > 0 || item.durationSeconds > 0)
        }
        guard manager.activeProfileID != nil, !unfinished.isEmpty else {
            continueItems = []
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
    }

    private func resolveTitle(for target: WatchTarget, known: [String: Title]) async -> Title? {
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

    private func removeWatchProgress(_ entry: ContinueWatchingEntry) {
        Task {
            try? await container.profileManager.removeWatchProgress(
                target: entry.progress.target
            )
        }
    }

    // MARK: - Actions

    private func toggleLibrary(_ title: Title) {
        Task {
            if container.profileManager.library.contains(where: { $0.title.id == title.id }) {
                try? await container.profileManager.removeFromLibrary(titleID: title.id)
            } else {
                _ = try? await container.profileManager.addToLibrary(title)
            }
        }
    }

    private func resolvePlayableTitle(_ title: Title) async -> Title {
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

    private func play(_ entry: ContinueWatchingEntry, fromBeginning: Bool = false) {
        var episode: (season: Int, number: Int)?
        if case .episode(_, let season, let number) = entry.progress.target {
            episode = (season, number)
        }
        play(entry.title, id: entry.id, episode: episode, fromBeginning: fromBeginning)
    }

    /// Starts playing with the Stream used before, or asks for one when there
    /// is none. Tapping again while it is looking stops it.
    private func play(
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
            let title = await resolvePlayableTitle(title)
            let target = await container.playTarget(for: title, episode: episode)
            guard !Task.isCancelled else { return }
            guard let target else {
                // Every Episode so far has been watched.
                startingID = nil
                router.push(title)
                return
            }
            let start = await container.prepareStreamStart(title: title, episode: target.episode)
            guard !Task.isCancelled else { return }
            startingID = nil
            switch start.outcome {
            case .autoPlay(let stream, let available):
                // Its own task, so leaving Home can't interrupt it.
                Task {
                    await container.startPlayback(
                        title: title,
                        episode: target.episode,
                        nextEpisode: target.nextEpisode,
                        initialStream: stream,
                        availableStreams: available,
                        search: start.search,
                        fromBeginning: fromBeginning
                    )
                }
            case .openPicker(let message):
                pickerContext = StreamPickerContext(
                    title: title,
                    episode: target.episode,
                    nextEpisode: target.nextEpisode,
                    purpose: .play,
                    initialMessage: message,
                    fromBeginning: fromBeginning
                )
            }
        }
    }

    private func cancelStart() {
        startTask?.cancel()
        startTask = nil
        startingID = nil
    }

    private func launchPendingPickerPlayback() {
        guard let pending = pendingPickerPlayback else { return }
        pendingPickerPlayback = nil
        Task {
            await container.startPlayback(
                title: pending.title,
                episode: pending.episode,
                nextEpisode: pending.nextEpisode,
                initialStream: pending.stream,
                availableStreams: pending.availableStreams,
                fromBeginning: pending.fromBeginning
            )
        }
    }
}

// MARK: - Shelf placeholder

private struct HomeShelfLoadingPlaceholder: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(VesperFont.section)
                .foregroundStyle(VesperTheme.textPrimary)

            HStack(spacing: 10) {
                ProgressView().tint(VesperTheme.textSecondary)
                Text("Loading \(title)…")
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 28)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                    .fill(VesperTheme.surface.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
        }
    }
}
