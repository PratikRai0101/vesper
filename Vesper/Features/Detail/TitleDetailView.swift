import SwiftUI

private struct TrailerPresentation: Identifiable {
    let id = UUID()
    let key: String
    let title: String
}

/// Film and series page: full-bleed hero, Play/Resume with the Stream used
/// last or the best one, Stream line with Change, full "More like this",
/// "More from …", who made it / good to know (film), and the season chip with
/// Episode cards and long-press actions (series).
struct TitleDetailView: View {
    let title: Title

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var loader: TitleDetailLoader?
    @State private var streamsLoader: TitleStreamsLoader?
    @State private var selectedSeason: Int?
    @State private var episodes: [Episode] = []
    @State private var isLoadingEpisodes = false
    @State private var episodesError: String?
    @State private var episodeLoadGeneration = 0
    @State private var appliedDetailsVersion = 0

    @State private var pickerContext: StreamPickerContext?
    @State private var pickerLoader: TitleStreamsLoader?
    @State private var pickerOwnsLoader = false

    @State private var noticeMessage: String?
    @State private var isAggregating = false
    @State private var playTask: Task<Void, Never>?
    @State private var libraryBusy = false
    @State private var feedbackBusy = false
    @State private var trailerItem: TrailerPresentation?

    @State private var moreLikeResults: [Title] = []
    @State private var isLoadingMoreLike = true
    @State private var moreFromItems: [Title] = []

    // MARK: - Loader state

    private var details: TitleDetails? { loader?.details }
    private var isLoadingDetails: Bool { loader?.isLoadingDetails ?? false }
    private var usingCinemetaFallback: Bool { loader?.usingCinemetaFallback ?? false }
    private var detailsError: String? { loader?.detailsError }

    // MARK: - Derived state

    private var currentTitle: Title {
        details?.title ?? title
    }

    private var tmdbKeyEmpty: Bool {
        container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private var isInLibrary: Bool {
        container.profileManager.library.contains { $0.title.id == currentTitle.id }
    }

    private var currentFeedback: RecommendationFeedbackKind? {
        container.profileManager.recommendationState
            .feedback(for: TitleIdentity(title: currentTitle))?.kind
    }

    private var titleWatchProgress: [WatchProgress] {
        container.profileManager.watchProgress.filter {
            $0.target.titleID == currentTitle.id
        }
    }

    private var movieProgress: WatchProgress? {
        titleWatchProgress.first { item in
            guard !item.isCompleted, item.positionSeconds > 0 else { return false }
            if case .title = item.target { return true }
            return false
        }
    }

    private var resumeEpisodeTarget: (season: Int, episode: Int)? {
        for item in titleWatchProgress where !item.isCompleted && item.positionSeconds > 0 {
            if case .episode(_, let season, let episode) = item.target {
                return (season, episode)
            }
        }
        return nil
    }

    private var primaryEpisode: Episode? {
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
    private var mainEpisode: Episode? {
        currentTitle.kind == .movie ? nil : (primaryEpisode ?? episodes.first)
    }

    private var primaryButtonTitle: String {
        TitleDetailCopy.primaryButtonTitle(
            title: currentTitle,
            episode: mainEpisode,
            movieHasProgress: movieProgress != nil,
            episodeProgress: mainEpisode.flatMap { episodeProgress(for: $0) }
        )
    }

    private var trailerKey: String? {
        let raw = details?.trailerYouTubeKey ?? title.trailerYouTubeKey
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var blenderFilm: BlenderStudioFilm? {
        BlenderStudioCatalog.film(matching: currentTitle)
    }

    private var blenderEnabled: Bool {
        container.profileManager.settings.blenderStudioEnabled
    }

    private var moreFromTarget: MoreFromTarget? {
        // A Blender Studio film gets the shelf built from the catalogue.
        if blenderFilm != nil, blenderEnabled { return nil }
        return TitleDetailCopy.moreFromTarget(title: currentTitle, details: details)
    }

    private var playbackSummary: TitlePlaybackSummary {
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

    private var streamsTaskKey: String {
        let current = currentTitle
        let ep: Episode? = current.kind == .series ? mainEpisode : nil
        return [
            current.id,
            current.kind.rawValue,
            current.externalIDs.imdbID ?? "",
            ep?.id ?? "-"
        ].joined(separator: "|")
    }

    private var moreLikeTaskKey: String {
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

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            let backdropHeight = self.backdropHeight(layout: layout)

            ZStack(alignment: .topLeading) {
                VesperTheme.canvas.ignoresSafeArea()

                ScrollView {
                    ZStack(alignment: .topLeading) {
                        TitleDetailBackdropView(
                            title: currentTitle,
                            layout: layout,
                            width: proxy.size.width,
                            height: backdropHeight
                        )

                        VStack(alignment: .leading, spacing: 0) {
                            TitleDetailHeroView(
                                title: currentTitle,
                                details: details,
                                layout: layout,
                                facts: TitleDetailCopy.factsLine(
                                    title: currentTitle,
                                    details: details,
                                    summary: playbackSummary,
                                    episodeCount: episodes.count
                                ),
                                primaryTitle: primaryButtonTitle,
                                isAggregating: isAggregating,
                                trailerAvailable: trailerKey != nil,
                                isInLibrary: isInLibrary,
                                libraryBusy: libraryBusy,
                                feedback: currentFeedback,
                                statusText: playbackSummary.statusText,
                                onPlay: playPrimary,
                                onTrailer: openTrailer,
                                onLibrary: toggleLibrary,
                                onLove: { toggleFeedback(.liked) },
                                onNotForMe: { toggleFeedback(.disliked) },
                                onDownload: openDownloadPicker,
                                onChange: openChangeStream
                            )

                            statusMessages(layout: layout, margin: margin)
                            sections(layout: layout)
                            Color.clear.frame(height: 56)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .scrollIndicators(.hidden)
                .background(VesperTheme.canvas)

                VesperRoundIconButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: "Back",
                    size: VesperLayout.backButtonSize,
                    fill: .glass,
                    iconSize: 19,
                    iconWeight: .semibold,
                    action: { router.goBack() }
                )
                .padding(.top, 26)
                .padding(.leading, 32)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay {
                if let context = pickerContext, let loader = pickerLoader {
                    StreamPickerOverlay(
                        context: context,
                        loader: loader,
                        onClose: { closePicker(cancelOwned: true) },
                        onPlay: { stream, available in
                            startFromPicker(
                                context: context,
                                loader: loader,
                                stream: stream,
                                available: available
                            )
                        },
                        onOpenSources: {
                            closePicker(cancelOwned: true)
                            router.open(.sources)
                        },
                        onOpenTitle: { target in
                            closePicker(cancelOwned: true)
                            router.push(target)
                        },
                        onOpenSettings: {
                            closePicker(cancelOwned: true)
                            router.openSettings(.filmInformation)
                        }
                    )
                    .transition(.opacity)
                    .zIndex(20)
                }
            }
        }
        .background(VesperTheme.canvas.ignoresSafeArea())
        .fullScreenCover(item: $trailerItem) { item in
            YouTubeTrailerSheet(videoKey: item.key, title: item.title)
        }
        .task(id: title.id) {
            await loadInitialDetails()
        }
        .task(id: loader?.detailsVersion) {
            await applyVersionIfNeeded()
        }
        .task(id: streamsTaskKey) {
            syncStreamsLoader()
        }
        .task(id: moreLikeTaskKey) {
            await loadMoreLike()
        }
        .task(id: moreFromTarget) {
            await loadMoreFrom(moreFromTarget)
        }
        .onDisappear {
            cancelPlayTask()
        }
    }

    private func backdropHeight(layout: VesperLayoutClass) -> CGFloat {
        switch (layout, currentTitle.kind) {
        case (.landscape, .movie): return 760
        case (.landscape, .series): return 672
        case (.portrait, _): return 800
        case (.compact, _): return 540
        }
    }

    // MARK: - Messages

    @ViewBuilder
    private func statusMessages(layout: VesperLayoutClass, margin: CGFloat) -> some View {
        let showsFallback = usingCinemetaFallback && !tmdbKeyEmpty
        let showsLoading = isLoadingDetails && details == nil
        if noticeMessage != nil || showsFallback || detailsError != nil || showsLoading {
            VStack(alignment: .leading, spacing: 10) {
                if let noticeMessage {
                    VesperMessageBanner(
                        tone: .warning,
                        message: noticeMessage,
                        actionTitle: "Dismiss",
                        action: { self.noticeMessage = nil }
                    )
                }
                if showsFallback {
                    VesperMessageBanner(
                        tone: .warning,
                        message: "TMDB unreachable — showing Cinemeta catalog",
                        actionTitle: "Retry",
                        action: { Task { await loader?.reload() } }
                    )
                }
                if let detailsError {
                    VesperMessageBanner(
                        tone: .error,
                        message: detailsError,
                        actionTitle: "Retry",
                        action: { Task { await loader?.reload() } }
                    )
                    if tmdbKeyEmpty && !usingCinemetaFallback {
                        Button {
                            router.openSettings(.filmInformation)
                        } label: {
                            Label("Add TMDB API Key in Settings", systemImage: "key.horizontal")
                        }
                        .buttonStyle(VesperGlassPillButtonStyle())
                    }
                }
                if showsLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Loading Title details…")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func sections(layout: VesperLayoutClass) -> some View {
        VStack(alignment: .leading, spacing: layout == .landscape ? 40 : (layout == .portrait ? 36 : 32)) {
            if currentTitle.kind == .series {
                SeriesEpisodesSection(
                    title: currentTitle,
                    details: details,
                    episodes: episodes,
                    selectedSeason: selectedSeason,
                    isLoadingEpisodes: isLoadingEpisodes,
                    episodesError: episodesError,
                    emptyMessage: seriesEmptyMessage,
                    showsSettingsButton: seriesShowsSettingsButton,
                    watchProgress: container.profileManager.watchProgress,
                    layout: layout,
                    onSelectSeason: selectSeason,
                    onPlayEpisode: { beginPlay(episode: $0) },
                    onDownloadEpisode: { openDownloadPicker(episode: $0) },
                    onChooseStream: { openStreamPage(episode: $0, purpose: .play) },
                    onMarkWatched: { markEpisodeWatched($0) },
                    onMarkUnwatched: { markEpisodeUnwatched($0) },
                    onRetry: {
                        if let season = selectedSeason {
                            Task { await loadEpisodes(season: season, tmdbID: currentTitle.tmdbID) }
                        }
                    },
                    onOpenSettings: { router.openSettings(.filmInformation) }
                )
            }

            TitleMoreLikeShelfView(
                items: moreLikeResults,
                isLoading: isLoadingMoreLike,
                layout: layout,
                onOpenTitle: { router.push($0) },
                onOpenAll: { router.openMore(.moreLike(currentTitle)) }
            )

            if let film = blenderFilm, blenderEnabled {
                StudioLandscapeShelf(
                    title: "More from Blender Studio",
                    items: BlenderStudioCatalog.moreFromItems(excluding: film),
                    layout: layout,
                    showsArrow: true,
                    onHeadingTap: { router.openStudio() },
                    onSelect: { item in openBlenderShelfItem(item) }
                )
            } else if let target = moreFromTarget {
                TitleMoreFromShelfView(
                    name: target.name,
                    items: moreFromItems,
                    layout: layout,
                    onOpenTitle: { router.push($0) },
                    onOpenAll: { router.openMore(target.source) }
                )
            }

            if currentTitle.kind == .movie {
                let who = TitleDetailCopy.whoMadeItRows(details: details)
                let good = goodToKnowRows()
                if !who.isEmpty || !good.isEmpty {
                    TitleFactsColumnsView(
                        whoRows: who,
                        goodRows: good,
                        layout: layout
                    )
                }
            }
        }
    }

    private func goodToKnowRows() -> [TitleFactRow] {
        var rows = TitleDetailCopy.goodToKnowRows(
            title: currentTitle,
            details: details,
            ranked: streamsLoader?.ranked ?? []
        )
        if let film = blenderFilm, blenderEnabled {
            rows.append(TitleFactRow(label: "Credit", value: film.credit))
        }
        return rows
    }

    private var seriesEmptyMessage: String? {
        if usingCinemetaFallback && details != nil {
            return "No Episodes are available for this season."
        }
        if detailsError == nil && !tmdbKeyEmpty && details != nil {
            return "No Episodes are available for this season."
        }
        return nil
    }

    private var seriesShowsSettingsButton: Bool {
        detailsError != nil || tmdbKeyEmpty
    }

    // MARK: - Details loading

    private func loadInitialDetails() async {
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

    private func applyVersionIfNeeded() async {
        guard let version = loader?.detailsVersion, version > 0,
              version != appliedDetailsVersion,
              let loaded = loader?.details else { return }
        await applyLoadedDetails(loaded)
        if !Task.isCancelled {
            appliedDetailsVersion = version
        }
    }

    private func applyLoadedDetails(_ loaded: TitleDetails) async {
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

    private func loadEpisodes(season: Int, tmdbID: Int) async {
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

    private func loadCinemetaEpisodesIfPossible(season: Int) async throws -> [Episode]? {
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

    private func loadCinemetaEpisodes(season: Int) async throws -> [Episode] {
        guard let loaded = try await loadCinemetaEpisodesIfPossible(season: season) else {
            throw CinemetaFallbackError.missingIMDbID
        }
        return loaded
    }

    private func selectSeason(_ seasonNumber: Int) {
        guard selectedSeason != seasonNumber else { return }
        selectedSeason = seasonNumber
        episodes = []
        episodesError = nil
        Task {
            await loadEpisodes(season: seasonNumber, tmdbID: currentTitle.tmdbID)
        }
    }

    private func lastCompletedEpisode(titleID: String) -> (season: Int, episode: Int)? {
        container.profileManager.watchProgress
            .compactMap { item -> (season: Int, episode: Int)? in
                guard item.target.titleID == titleID, item.isCompleted,
                      case .episode(_, let season, let episode) = item.target,
                      season > 0 else { return nil }
                return (season, episode)
            }
            .max { $0 < $1 }
    }

    private func nextUpSeason(titleID: String, seasons: [SeasonSummary]) -> Int? {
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

    private func episodeProgress(for episode: Episode) -> WatchProgress? {
        let target = WatchTarget.episode(
            titleID: currentTitle.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber
        )
        return titleWatchProgress.first { $0.target == target }
    }

    private func nextEpisode(after episode: Episode?) -> Episode? {
        guard let episode else { return nil }
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }),
              index + 1 < episodes.count else {
            return nil
        }
        return episodes[index + 1]
    }

    // MARK: - Stream loader

    private func syncStreamsLoader() {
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

    private func loaderForPicker(title: Title, episode: Episode?) -> TitleStreamsLoader {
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

    private func streamsLoaderForPlay(title: Title, episode: Episode?) -> TitleStreamsLoader {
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

    private func playPrimary() {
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

    private func beginPlay(episode: Episode?) {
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

    private func launchPlayback(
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
    private func offerLateStreams(from loader: TitleStreamsLoader, to controller: PlayerController) {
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

    private func cancelPlayTask() {
        playTask?.cancel()
        playTask = nil
        isAggregating = false
    }

    private func openChangeStream() {
        if currentTitle.kind == .series, mainEpisode == nil {
            playPrimary()
            return
        }
        openStreamPage(episode: mainEpisode, purpose: .play)
    }

    private func openDownloadPicker() {
        if let film = blenderFilm, blenderEnabled,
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

    private func openDownloadPicker(episode: Episode) {
        openStreamPage(episode: episode, purpose: .download)
    }

    private func openStreamPage(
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

    private func closePicker(cancelOwned: Bool) {
        if cancelOwned, pickerOwnsLoader {
            pickerLoader?.cancel()
        }
        pickerContext = nil
        pickerLoader = nil
        pickerOwnsLoader = false
    }

    private func startFromPicker(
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

    private func openTrailer() {
        guard let key = trailerKey else { return }
        trailerItem = TrailerPresentation(key: key, title: currentTitle.name)
    }

    private func toggleLibrary() {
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

    private func toggleFeedback(_ kind: RecommendationFeedbackKind) {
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

    private func markEpisodeWatched(_ episode: Episode) {
        let targetTitle = currentTitle
        Task {
            try? await EpisodeWatchActions.markWatched(
                episode: episode,
                title: targetTitle,
                in: container.profileManager
            )
        }
    }

    private func markEpisodeUnwatched(_ episode: Episode) {
        let targetTitle = currentTitle
        Task {
            try? await EpisodeWatchActions.markUnwatched(
                episode: episode,
                title: targetTitle,
                in: container.profileManager
            )
        }
    }

    // MARK: - More lists

    private func loadMoreLike() async {
        guard let profileID = container.profileManager.activeProfileID else {
            moreLikeResults = []
            isLoadingMoreLike = false
            return
        }
        let seed = currentTitle
        let state = container.profileManager.activeProfileState
        isLoadingMoreLike = true
        let ranked = await container.recommendationService.moreLikeThis(
            for: seed,
            profileID: profileID,
            profileState: state,
            now: Date()
        )
        guard !Task.isCancelled else { return }
        moreLikeResults = ranked.map(\.title)
        isLoadingMoreLike = false
    }

    private func loadMoreFrom(_ target: MoreFromTarget?) async {
        moreFromItems = []
        guard let target else { return }
        let listLoader = container.makeMoreListLoader(for: target.source)
        await listLoader.loadFirstIfNeeded()
        guard !Task.isCancelled else { return }
        moreFromItems = listLoader.items.filter { $0.id != currentTitle.id }
    }

    private func openBlenderShelfItem(_ item: BlenderStudioShelfItem) {
        switch item.destination {
        case .film(let film):
            router.push(BlenderStudioCatalog.title(for: film))
        case .series(let series):
            router.openStudioSeries(series.id)
        }
    }

    private static func deduplicatedRanked(_ ranked: [RankedStream]) -> [RankedStream] {
        var seen = Set<String>()
        return ranked.filter {
            seen.insert(StreamRanker.deduplicationKey(for: $0.stream)).inserted
        }
    }
}
