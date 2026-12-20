import SwiftUI

struct TitleDetailView: View {
    let title: Title

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL

    @State private var loader: TitleDetailLoader?
    @State private var selectedSeason: Int?
    @State private var episodes: [Episode] = []
    @State private var isLoadingEpisodes = false
    @State private var episodesError: String?
    @State private var episodeLoadGeneration = 0
    @State private var appliedDetailsVersion = 0
    @State private var pickerContext: StreamPickerContext?
    @State private var pendingPickerPlayback: PendingPlayback?
    @State private var noticeMessage: String?
    @State private var isAggregating = false
    @State private var streamStartTask: Task<Void, Never>?
    @State private var libraryBusy = false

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

    /// The furthest completed Episode, ignoring specials.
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

    /// The season holding the Episode after the last completed one.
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

    private var primaryButtonTitle: String {
        if currentTitle.kind == .movie {
            return movieProgress != nil ? "Resume" : "Play"
        }
        guard let episode = primaryEpisode else { return "Play" }
        let label = "S\(episode.seasonNumber) · E\(episode.episodeNumber)"
        if let progress = episodeProgress(for: episode),
           !progress.isCompleted,
           progress.positionSeconds > 0 {
            return "Resume \(label)"
        }
        return "Play \(label)"
    }

    private var trailerKey: String? {
        let key = details?.trailerYouTubeKey ?? title.trailerYouTubeKey
        guard let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return key
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .frame(height: 500)
                    .clipped()

                VStack(alignment: .leading, spacing: 24) {
                    if let noticeMessage {
                        VesperMessageBanner(
                            tone: .warning,
                            message: noticeMessage,
                            actionTitle: "Dismiss",
                            action: { self.noticeMessage = nil }
                        )
                    }

                    if usingCinemetaFallback && !tmdbKeyEmpty {
                        VesperMessageBanner(
                            tone: .warning,
                            message: "TMDB unreachable — showing Cinemeta catalog",
                            actionTitle: "Retry",
                            action: { Task { await loader?.reload() } }
                        )
                    }

                    if let detailsError {
                        VStack(alignment: .leading, spacing: 10) {
                            VesperMessageBanner(
                                tone: .error,
                                message: detailsError,
                                actionTitle: "Retry",
                                action: { Task { await loader?.reload() } }
                            )
                            if tmdbKeyEmpty && !usingCinemetaFallback {
                                Button {
                                    router.open(.settings)
                                } label: {
                                    Label("Add TMDB API Key in Settings", systemImage: "key.horizontal")
                                }
                                .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
                            }
                        }
                    }

                    if isLoadingDetails {
                        HStack(spacing: 10) {
                            ProgressView().tint(VesperTheme.accent)
                            Text("Loading Title details…")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                    }

                    if let cast = details?.cast, !cast.isEmpty {
                        castSection(cast)
                    }

                    if currentTitle.kind == .series || !(details?.seasons.isEmpty ?? true) {
                        seasonsSection
                    }

                    TitleDetailMoreLikeThisSection(title: currentTitle)
                }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 48)
            }
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle(currentTitle.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: title.id) {
            // Returning from the player or a pushed Title re-runs this task;
            // keep the loaded details instead of starting over.
            if let loader, loader.title.id == title.id, loader.title.kind == title.kind {
                await loader.loadIfNeeded()
                return
            }
            loader?.cancel()
            appliedDetailsVersion = 0
            let newLoader = container.makeTitleDetailLoader(for: title)
            loader = newLoader
            await newLoader.loadIfNeeded()
        }
        .task(id: loader?.detailsVersion) {
            guard let version = loader?.detailsVersion, version > 0,
                  version != appliedDetailsVersion,
                  let loaded = loader?.details else { return }
            await applyLoadedDetails(loaded)
            if !Task.isCancelled {
                appliedDetailsVersion = version
            }
        }
        .onDisappear(perform: cancelStreamStart)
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
    }

    // MARK: - Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { proxy in
                Group {
                    if let url = TMDBImageURL.backdrop(currentTitle.backdropPath, size: "w1280")
                        ?? TMDBImageURL.poster(currentTitle.posterPath, size: "w780") {
                        AsyncImage(
                            url: url,
                            transaction: Transaction(animation: .easeInOut(duration: 0.25))
                        ) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                fallbackBackdrop
                            }
                        }
                    } else {
                        fallbackBackdrop
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
            }

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.5), location: 0.0),
                    .init(color: .clear, location: 0.3),
                    .init(color: .black.opacity(0.4), location: 0.6),
                    .init(color: .black.opacity(0.92), location: 0.88),
                    .init(color: .black, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            LinearGradient(
                colors: [.black.opacity(0.75), .clear],
                startPoint: .leading,
                endPoint: .center
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 12) {
                logoOrHeadline

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        VesperBadge(
                            text: currentTitle.kind == .movie ? "Movie" : "Series",
                            tint: VesperTheme.accent
                        )
                        if let year = VesperFormat.year(from: currentTitle.releaseDate) {
                            VesperBadge(text: year)
                        }
                        if let rating = currentTitle.rating, rating > 0 {
                            VesperBadge(
                                text: String(format: "%.1f", rating),
                                systemImage: "star.fill",
                                tint: VesperTheme.warning
                            )
                        }
                        if currentTitle.kind == .movie,
                           let runtime = VesperFormat.runtime(minutes: currentTitle.runtimeMinutes) {
                            VesperBadge(text: runtime)
                        }
                        if currentTitle.kind == .series,
                           let seasons = currentTitle.numberOfSeasons,
                           seasons > 0 {
                            VesperBadge(text: seasons == 1 ? "1 Season" : "\(seasons) Seasons")
                        }
                        ForEach(currentTitle.genres.prefix(3), id: \.self) { genre in
                            VesperBadge(text: genre)
                        }
                    }
                }

                if !currentTitle.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(currentTitle.overview)
                        .font(VesperFont.body)
                        .foregroundStyle(Color.white.opacity(0.78))
                        .lineLimit(3)
                        .frame(maxWidth: 680, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Button {
                            playPrimary()
                        } label: {
                            HStack(spacing: 7) {
                                if isAggregating {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(VesperTheme.accentForeground)
                                } else {
                                    Image(systemName: "play.fill")
                                }
                                Text(isAggregating ? "Finding Stream…" : primaryButtonTitle)
                            }
                        }
                        .buttonStyle(VesperPrimaryButtonStyle())
                        .disabled(isAggregating)

                        if offersOtherStreams(episode: mainEpisode) {
                            Button {
                                chooseStream(episode: mainEpisode)
                            } label: {
                                Label("Change Stream", systemImage: "list.bullet")
                            }
                            .buttonStyle(VesperSecondaryButtonStyle())
                        }

                        Button {
                            toggleLibrary()
                        } label: {
                            HStack(spacing: 6) {
                                if libraryBusy {
                                    ProgressView().controlSize(.small).tint(VesperTheme.accent)
                                } else {
                                    Image(systemName: isInLibrary ? "checkmark" : "plus")
                                }
                                Text(isInLibrary ? "In Library" : "Add to Library")
                            }
                        }
                        .buttonStyle(
                            VesperSecondaryButtonStyle(
                                tint: isInLibrary ? VesperTheme.accent : VesperTheme.textPrimary
                            )
                        )
                        .disabled(libraryBusy)

                        TitleDetailFeedbackButtons(title: currentTitle)

                        Button {
                            openDownloadPicker()
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle())

                        if trailerKey != nil {
                            Button {
                                openTrailer()
                            } label: {
                                Label("Trailer", systemImage: "play.rectangle")
                            }
                            .buttonStyle(VesperSecondaryButtonStyle())
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fallbackBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, VesperTheme.surface, .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: currentTitle.kind == .movie ? "film" : "tv")
                .font(.system(size: 56, weight: .thin))
                .foregroundStyle(VesperTheme.textTertiary.opacity(0.55))
        }
    }

    @ViewBuilder
    private var logoOrHeadline: some View {
        if let logoPath = details?.logoPath ?? currentTitle.logoPath,
           let logoURL = TMDBImageURL.logo(logoPath, size: "w500") {
            AsyncImage(url: logoURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                default:
                    headline
                }
            }
            .frame(maxWidth: 300, maxHeight: 84, alignment: .leading)
        } else {
            headline
        }
    }

    private var headline: some View {
        Text(currentTitle.name)
            .font(VesperFont.hero(46))
            .foregroundStyle(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.55)
            .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 4)
    }

    // MARK: - Cast

    private func castSection(_ cast: [CastMember]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Cast")
                .font(VesperFont.section)
                .foregroundStyle(VesperTheme.textPrimary)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(cast.prefix(16)) { member in
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear
                                .frame(width: 92, height: 112)
                                .overlay {
                                    ZStack {
                                        VesperTheme.surfaceElevated
                                        if let url = TMDBImageURL.profile(member.profilePath, size: "w185") {
                                            AsyncImage(url: url) { phase in
                                                switch phase {
                                                case .success(let image):
                                                    image.resizable().scaledToFill()
                                                default:
                                                    Image(systemName: "person.fill")
                                                        .font(.system(size: 24, weight: .medium))
                                                        .foregroundStyle(VesperTheme.textTertiary)
                                                }
                                            }
                                        } else {
                                            Image(systemName: "person.fill")
                                                .font(.system(size: 24, weight: .medium))
                                                .foregroundStyle(VesperTheme.textTertiary)
                                        }
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                                )

                            Text(member.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(VesperTheme.textPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if let character = member.character, !character.isEmpty {
                                Text(character)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(VesperTheme.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 96, alignment: .leading)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Seasons & Episodes

    private var seasonsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Seasons & Episodes")
                .font(VesperFont.section)
                .foregroundStyle(VesperTheme.textPrimary)

            if currentTitle.kind == .series, isLoadingDetails, details == nil {
                HStack(spacing: 10) {
                    ProgressView().tint(VesperTheme.accent)
                    Text("Loading Seasons…")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                }
            } else if let seasons = details?.seasons, !seasons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { season in
                            VesperFilterChip(
                                title: season.name,
                                count: season.episodeCount,
                                isSelected: selectedSeason == season.seasonNumber
                            ) {
                                selectSeason(season.seasonNumber)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if currentTitle.kind == .series {
                episodeContent
            }
        }
    }

    @ViewBuilder
    private var episodeContent: some View {
        if isLoadingEpisodes {
            HStack(spacing: 10) {
                ProgressView().tint(VesperTheme.accent)
                Text("Loading Episodes…")
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
            }
            .padding(.vertical, 12)
        } else if let episodesError {
            VesperMessageBanner(
                tone: .error,
                message: episodesError,
                actionTitle: "Retry",
                action: {
                    if let season = selectedSeason {
                        Task { await loadEpisodes(season: season, tmdbID: currentTitle.tmdbID) }
                    }
                }
            )
        } else if episodes.isEmpty {
            if usingCinemetaFallback && details != nil {
                Text("No Episodes are available for this season.")
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .padding(.vertical, 8)
            } else if detailsError == nil && !tmdbKeyEmpty && details != nil {
                Text("No Episodes are available for this season.")
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .padding(.vertical, 8)
            } else if detailsError != nil || tmdbKeyEmpty {
                Button {
                    router.open(.settings)
                } label: {
                    Label("Add TMDB API Key in Settings to load Episodes", systemImage: "key.horizontal")
                }
                .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
            }
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 310), spacing: 20, alignment: .top)],
                alignment: .leading,
                spacing: 20
            ) {
                ForEach(episodes) { episode in
                    episodeCard(episode)
                }
            }
        }
    }

    private func episodeCard(_ episode: Episode) -> some View {
        let progress = episodeProgress(for: episode)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                beginPlay(episode: episode)
            } label: {
                episodeStill(episode)
                    .overlay {
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.55))
                            Image(systemName: "play.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: 1)
                        }
                        .frame(width: 44, height: 44)
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let progress, !progress.isCompleted, progress.positionSeconds > 0 {
                            Text("Resume \(VesperFormat.timecode(progress.positionSeconds))")
                                .font(VesperFont.micro.monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.72), in: Capsule())
                                .padding(8)
                        }
                    }
            }
            .buttonStyle(.plain)

            if let progress, progress.progressFraction > 0 {
                VesperProgressBar(
                    value: progress.progressFraction,
                    tint: progress.isCompleted ? VesperTheme.success : VesperTheme.accent,
                    height: 3
                )
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("S\(episode.seasonNumber) · E\(episode.episodeNumber)")
                    .font(VesperFont.micro)
                    .foregroundStyle(VesperTheme.accent)
                if let runtime = VesperFormat.runtime(minutes: episode.runtimeMinutes) {
                    Text(runtime)
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }
                if let rating = episode.rating, rating > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(String(format: "%.1f", rating))
                            .font(VesperFont.caption.monospacedDigit())
                    }
                    .foregroundStyle(VesperTheme.warning)
                }
                Spacer(minLength: 4)
                if let progress, progress.isCompleted {
                    Label("Watched", systemImage: "checkmark.circle.fill")
                        .font(VesperFont.micro)
                        .foregroundStyle(VesperTheme.success)
                }
            }

            Text(episode.name)
                .font(VesperFont.headline)
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if !episode.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(episode.overview)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    beginPlay(episode: episode)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
                .disabled(isAggregating)

                if offersOtherStreams(episode: episode) {
                    Button {
                        chooseStream(episode: episode)
                    } label: {
                        Image(systemName: "list.bullet")
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                    .accessibilityLabel("Change Stream")
                }

                Button {
                    openDownloadPicker(episode: episode)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .buttonStyle(VesperSecondaryButtonStyle())

                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private func episodeStill(_ episode: Episode) -> some View {
        Color.clear
            .aspectRatio(VesperTheme.backdropAspectRatio, contentMode: .fit)
            .overlay {
                ZStack {
                    VesperTheme.surfaceElevated
                    if let url = TMDBImageURL.still(episode.stillPath, size: "w780") {
                        AsyncImage(
                            url: url,
                            transaction: Transaction(animation: .easeInOut(duration: 0.2))
                        ) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            default:
                                Image(systemName: "photo")
                                    .font(.system(size: 22, weight: .medium))
                                    .foregroundStyle(VesperTheme.textTertiary)
                            }
                        }
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(VesperTheme.textTertiary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
    }

    // MARK: - Loading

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

    /// The Episode the main Play button starts; nil for movies.
    private var mainEpisode: Episode? {
        currentTitle.kind == .movie ? nil : primaryEpisode ?? episodes.first
    }

    private func openDownloadPicker() {
        if currentTitle.kind == .series {
            guard !episodes.isEmpty else {
                playPrimary()
                return
            }
            openDownloadPicker(episode: primaryEpisode ?? episodes.first)
        } else {
            openDownloadPicker(episode: nil)
        }
    }

    private func openDownloadPicker(episode: Episode?) {
        pickerContext = StreamPickerContext(
            title: currentTitle,
            episode: episode,
            nextEpisode: nextEpisode(after: episode),
            purpose: .download
        )
    }

    private func beginPlay(episode: Episode?) {
        noticeMessage = nil
        guard container.startsWithoutPicker(title: currentTitle, episode: episode) else {
            chooseStream(episode: episode)
            return
        }
        guard !isAggregating else { return }
        isAggregating = true
        let targetTitle = currentTitle
        let following = nextEpisode(after: episode)
        streamStartTask = Task {
            let start = await container.prepareStreamStart(title: targetTitle, episode: episode)
            guard !Task.isCancelled else { return }
            isAggregating = false
            switch start.outcome {
            case .autoPlay(let stream, let available):
                // Its own task, so leaving this screen can't interrupt it.
                Task {
                    await container.startPlayback(
                        title: targetTitle,
                        episode: episode,
                        nextEpisode: following,
                        initialStream: stream,
                        availableStreams: available,
                        search: start.search
                    )
                }
            case .openPicker(let message):
                chooseStream(episode: episode, message: message)
            }
        }
    }

    private func cancelStreamStart() {
        streamStartTask?.cancel()
        streamStartTask = nil
        isAggregating = false
    }

    private func chooseStream(episode: Episode?, message: String? = nil) {
        cancelStreamStart()
        pickerContext = StreamPickerContext(
            title: currentTitle,
            episode: episode,
            nextEpisode: nextEpisode(after: episode),
            purpose: .play,
            initialMessage: message
        )
    }

    /// Play starts right away once a Stream is known, so choosing another one
    /// needs its own button.
    private func offersOtherStreams(episode: Episode?) -> Bool {
        (currentTitle.kind == .movie || episode != nil)
            && container.startsWithoutPicker(title: currentTitle, episode: episode)
    }

    private func toggleLibrary() {
        guard !libraryBusy else { return }
        let currentlyInLibrary = isInLibrary
        libraryBusy = true
        Task {
            do {
                if currentlyInLibrary {
                    try await container.profileManager.removeFromLibrary(titleID: currentTitle.id)
                } else {
                    try await container.profileManager.addToLibrary(currentTitle)
                }
            } catch {
                noticeMessage = error.localizedDescription
            }
            libraryBusy = false
        }
    }

    private func openTrailer() {
        guard let key = trailerKey,
              let url = URL(string: "https://www.youtube.com/watch?v=\(key)") else {
            return
        }
        openURL(url)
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
