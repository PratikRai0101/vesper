import SwiftUI

struct HomeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var trendingTitles: [Title] = []
    @State private var popularMovies: [Title] = []
    @State private var popularSeries: [Title] = []
    @State private var topRated: [Title] = []
    @State private var heroTitles: [Title] = []
    @State private var stremioShelves: [StremioShelf] = []
    @State private var continueItems: [ContinueWatchingEntry] = []

    @State private var isLoadingTMDB = false
    @State private var isLoadingStremio = false
    @State private var usingCinemetaFallback = false
    @State private var isAggregatingTitleID: String?
    @State private var resolvingPreviewID: String?
    @State private var tmdbError: String?
    @State private var stremioAlertMessage: String?

    @State private var pickerContext: StreamPickerContext?
    @State private var pendingPickerPlayback: PendingPlayback?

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

                if let tmdbError {
                    VesperMessageBanner(
                        tone: .error,
                        message: tmdbError,
                        actionTitle: "Retry",
                        action: { Task { await loadTMDB() } }
                    )
                    .padding(.horizontal, 24)
                }

                if usingCinemetaFallback {
                    VesperMessageBanner(
                        tone: .warning,
                        message: "TMDB unreachable — showing Cinemeta catalog",
                        actionTitle: "Retry",
                        action: { Task { await loadTMDB() } }
                    )
                    .padding(.horizontal, 24)
                }

                if !hero.isEmpty {
                    HeroSpotlightView(
                        titles: hero,
                        libraryIDs: libraryIDs,
                        onPlay: { handleHeroPlay($0) },
                        onDetails: { router.push($0) },
                        onToggleLibrary: { toggleLibrary($0) }
                    )
                }

                VStack(alignment: .leading, spacing: 28) {
                    if isAggregatingTitleID != nil {
                        HStack(spacing: 10) {
                            ProgressView().tint(VesperTheme.accent)
                            Text("Finding the best Stream…")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                    }

                    ContinueWatchingRow(
                        entries: continueItems,
                        onSelect: { entry in router.push(entry.title) },
                        onRemove: { entry in removeWatchProgress(entry) }
                    )

                    DownloadShelfRow(
                        downloads: completedDownloads,
                        onPlay: { item in
                            Task { _ = await container.playOfflineDownload(item) }
                        }
                    )

                    PosterShelfRow(title: "Trending Now", titles: trendingTitles) { title in
                        router.push(title)
                    }

                    PosterShelfRow(title: "Popular Movies", titles: popularMovies) { title in
                        router.push(title)
                    }

                    PosterShelfRow(title: "Popular Series", titles: popularSeries) { title in
                        router.push(title)
                    }

                    PosterShelfRow(title: "Top Rated", titles: topRated) { title in
                        router.push(title)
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

                    if isLoadingTMDB && trendingTitles.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView().tint(VesperTheme.textSecondary)
                            Text("Loading TMDB shelves…")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                    }

                    if showsEmptyState {
                        VesperEmptyState(
                            systemImage: "film.stack",
                            title: "Nothing here yet",
                            message: hasTMDBKey
                                ? "Install a Stremio Addon or Nuvio Plugin Repository in Sources to discover Streams and shelves."
                                : "Add your free TMDB API key in Settings, or install a Stremio Catalog Addon in Sources to see shelves here."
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
            await loadTMDB()
        }
        .task(id: stremioLoadKey) {
            await loadStremioShelves()
        }
        .task(id: continueLoadKey) {
            await loadContinueWatching()
        }
        .refreshable {
            await loadTMDB()
            await loadStremioShelves()
            await loadContinueWatching()
        }
        .sheet(item: $pickerContext, onDismiss: launchPendingPickerPlayback) { context in
            StreamPickerSheet(context: context) { stream, available in
                pendingPickerPlayback = PendingPlayback(
                    title: context.title,
                    episode: context.episode,
                    nextEpisode: context.nextEpisode,
                    stream: stream,
                    availableStreams: available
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
                Text("Add your free TMDB API key in Settings to unlock discovery & metadata, including posters, cast, trailers, and Seasons & Episodes.")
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
        if !heroTitles.isEmpty {
            return heroTitles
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
            && trendingTitles.isEmpty
            && popularMovies.isEmpty
            && popularSeries.isEmpty
            && topRated.isEmpty
            && stremioShelves.isEmpty
            && !isLoadingTMDB
            && !isLoadingStremio
            && tmdbError == nil
    }

    // MARK: - TMDB loading

    private func capture<T>(_ operation: @escaping () async throws -> T) async -> Result<T, Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }

    private func loadTMDB() async {
        let key = container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            trendingTitles = []
            popularMovies = []
            popularSeries = []
            topRated = []
            heroTitles = []
            tmdbError = nil
            usingCinemetaFallback = false
            await loadCinemetaFallback()
            return
        }

        let client = container.tmdbClient
        isLoadingTMDB = true
        tmdbError = nil

        async let trendingResult = capture { try await client.trending() }
        async let moviesResult = capture { try await client.popular(kind: .movie) }
        async let seriesResult = capture { try await client.popular(kind: .series) }
        async let topResult = capture { try await client.topRated(kind: .movie) }

        let (trending, movies, series, top) = await (
            trendingResult,
            moviesResult,
            seriesResult,
            topResult
        )
        guard !Task.isCancelled else { return }

        let moviesTitles = try? movies.get()
        let seriesTitles = try? series.get()
        let topTitles = try? top.get()

        var primaryFailure: String?
        if case .failure(let error) = trending {
            primaryFailure = error.localizedDescription
        }

        if primaryFailure != nil || (moviesTitles == nil && seriesTitles == nil && topTitles == nil) {
            await loadCinemetaFallback(fallbackFailureMessage: primaryFailure)
            return
        }

        usingCinemetaFallback = false
        popularMovies = moviesTitles ?? []
        popularSeries = seriesTitles ?? []
        topRated = topTitles ?? []

        var heroCandidates: [Title] = []
        if case .success(let titles) = trending {
            trendingTitles = titles
            heroCandidates = Array(
                titles.filter { $0.backdropPath != nil || $0.posterPath != nil }.prefix(5)
            )
            heroTitles = heroCandidates
        }

        tmdbError = nil
        isLoadingTMDB = false

        // Warm disk + memory image cache for visible hero backdrops and first-row posters.
        let prefetchURLs: [URL] =
            heroCandidates.compactMap { TMDBImageURL.backdrop($0.backdropPath) } +
            (trendingTitles.prefix(12) + popularMovies.prefix(10) + popularSeries.prefix(10))
                .compactMap { TMDBImageURL.poster($0.posterPath) }
        VesperImageCache.shared.prefetch(urls: prefetchURLs)

        if !heroCandidates.isEmpty {
            let enriched = await enrichHeroTitles(heroCandidates, client: client)
            if !Task.isCancelled {
                heroTitles = enriched
            }
        }
    }

    private func loadCinemetaFallback(fallbackFailureMessage: String? = nil) async {
        isLoadingTMDB = true
        let client = container.cinemetaClient
        do {
            let shelves = try await client.homeShelves(limit: 20)
            guard !Task.isCancelled else { return }
            let movies = shelves.movies
            let series = shelves.series
            trendingTitles = movies
            popularMovies = movies
            popularSeries = series
            topRated = []
            let candidates = Array(
                movies.filter { $0.backdropPath != nil || $0.posterPath != nil }.prefix(5)
            )
            heroTitles = candidates
            usingCinemetaFallback = true
            tmdbError = nil
        } catch {
            guard !Task.isCancelled else { return }
            usingCinemetaFallback = false
            tmdbError = fallbackFailureMessage ?? error.localizedDescription
        }
        isLoadingTMDB = false
    }

    private func enrichHeroTitles(_ candidates: [Title], client: TMDBClient) async -> [Title] {
        await withTaskGroup(of: (Int, Title).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    if let details = try? await client.titleDetails(
                        tmdbID: candidate.tmdbID,
                        kind: candidate.kind
                    ) {
                        return (index, details.title)
                    }
                    return (index, candidate)
                }
            }
            var pairs: [(Int, Title)] = []
            for await pair in group {
                pairs.append(pair)
            }
            return pairs.sorted { $0.0 < $1.0 }.map(\.1)
        }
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

        if rawID.hasPrefix("tt") {
            guard !tmdbKey.isEmpty else {
                stremioAlertMessage = "Add your free TMDB API key in Settings to resolve this Stremio Catalog Title into a canonical TMDB Title."
                return
            }
            resolvingPreviewID = preview.id
            let client = container.tmdbClient
            Task {
                defer { resolvingPreviewID = nil }
                do {
                    if let title = try await client.resolveExternalID(imdbID: rawID) {
                        router.push(title)
                    } else {
                        stremioAlertMessage = "TMDB could not resolve \(preview.name) from IMDb ID \(rawID)."
                    }
                } catch {
                    stremioAlertMessage = error.localizedDescription
                }
            }
            return
        }

        if AppContainer.tmdbID(from: rawID) != nil {
            guard !tmdbKey.isEmpty else {
                stremioAlertMessage = "Add your free TMDB API key in Settings to open this Stremio Catalog Title."
                return
            }
            resolvingPreviewID = preview.id
            let client = container.tmdbClient
            let kind: TitleKind = shelf.type == "movie" ? .movie : .series
            let tmdbID = AppContainer.tmdbID(from: rawID) ?? 0
            Task {
                defer { resolvingPreviewID = nil }
                do {
                    let details = try await client.titleDetails(tmdbID: tmdbID, kind: kind)
                    router.push(details.title)
                } catch {
                    stremioAlertMessage = error.localizedDescription
                }
            }
            return
        }

        stremioAlertMessage = "This Stremio Catalog entry (\(rawID)) has no IMDb or TMDB ID, so it cannot be mapped to a canonical Title. Install an Addon whose catalog uses IMDb IDs."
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
        if let details = try? await container.tmdbClient.titleDetails(
            tmdbID: title.tmdbID,
            kind: title.kind
        ) {
            return details.title
        }
        return title
    }

    private func handleHeroPlay(_ title: Title) {
        if title.kind == .series {
            router.push(title)
            return
        }
        let mode = container.profileManager.activeProfile?.playbackPreferences.streamStartMode
            ?? .picker
        let needsEnrichment = (title.externalIDs.imdbID?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && hasTMDBKey
            && title.tmdbID > 0

        if mode == .picker {
            if needsEnrichment {
                guard isAggregatingTitleID == nil else { return }
                isAggregatingTitleID = title.id
                Task {
                    let enriched = await resolvePlayableTitle(title)
                    isAggregatingTitleID = nil
                    guard !Task.isCancelled else { return }
                    pickerContext = StreamPickerContext(
                        title: enriched,
                        episode: nil,
                        nextEpisode: nil,
                        purpose: .play
                    )
                }
            } else {
                pickerContext = StreamPickerContext(
                    title: title,
                    episode: nil,
                    nextEpisode: nil,
                    purpose: .play
                )
            }
            return
        }
        guard isAggregatingTitleID == nil else { return }
        isAggregatingTitleID = title.id
        Task {
            let targetTitle = await resolvePlayableTitle(title)
            guard !Task.isCancelled else {
                isAggregatingTitleID = nil
                return
            }
            let ranked = await container.collectRankedStreams(for: targetTitle)
            isAggregatingTitleID = nil
            guard !Task.isCancelled else { return }
            let outcome = StreamStartPolicy.decide(
                rankedStreams: ranked,
                streamStartMode: .autoPlay
            )
            switch outcome {
            case .autoPlay(let stream, let available):
                await container.startPlayback(
                    title: targetTitle,
                    episode: nil,
                    nextEpisode: nil,
                    initialStream: stream,
                    availableStreams: available
                )
            case .openPicker(let message):
                pickerContext = StreamPickerContext(
                    title: targetTitle,
                    episode: nil,
                    nextEpisode: nil,
                    purpose: .play,
                    initialMessage: message
                )
            }
        }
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
                availableStreams: pending.availableStreams
            )
        }
    }
}
