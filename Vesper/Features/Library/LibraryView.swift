import SwiftUI

struct LibraryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var kindFilter: LibraryFilter = .all
    @State private var statusFilter: LibraryStatusFilter = .all
    @State private var sort: LibrarySort = .recentlyAdded
    @State private var genreFilter: String?
    @State private var searchText = ""
    @State private var showsSearchField = false
    @State private var showsFilterSheet = false
    @FocusState private var landscapeSearchFocused: Bool

    @State private var summaries: [LibraryItemSummary] = []
    @State private var displayed: [LibraryEntry] = []
    @State private var genreOptions: [String] = []
    @State private var isLoading = true
    @State private var loadGeneration = 0
    @State private var threeSession = LibraryThreeSession()
    @State private var recommendations = HomeRecommendationsLoader()

    private var manager: ProfileManager { container.profileManager }

    // MARK: - Reload keys

    private var reloadSignature: String {
        guard let profileID = manager.activeProfileID else { return "none" }
        let state = manager.activeProfileState
        let settings = manager.settings
        let addedMax = state.library.map(\.addedAt.timeIntervalSinceReferenceDate).max() ?? 0
        let openedMax = state.library.compactMap(\.lastOpenedAt?.timeIntervalSinceReferenceDate).max() ?? 0
        let progressMax = state.watchProgress.map(\.updatedAt.timeIntervalSinceReferenceDate).max() ?? 0
        let feedbackMax = state.recommendations.feedback
            .map(\.updatedAt.timeIntervalSinceReferenceDate)
            .max() ?? 0
        return [
            profileID.uuidString,
            String(state.library.count),
            String(addedMax),
            String(openedMax),
            String(state.watchProgress.count),
            String(progressMax),
            String(state.recommendations.feedback.count),
            String(feedbackMax),
            settings.tmdbAPIKey,
            settings.tmdbBaseURL
        ].joined(separator: "|")
    }

    private var displaySignature: String {
        [
            kindFilter.rawValue,
            statusFilter.rawValue,
            sort.rawValue,
            genreFilter ?? "",
            searchText,
            String(summaries.count),
            videos.map { "\($0.id) \($0.label)" }.joined(separator: ",")
        ].joined(separator: "|")
    }

    private var recommendationKey: String {
        guard let profileID = manager.activeProfileID else { return "none" }
        let settings = manager.settings
        return [
            profileID.uuidString,
            RecommendationFingerprint.make(profileID: profileID, state: manager.activeProfileState),
            settings.tmdbAPIKey,
            settings.tmdbBaseURL
        ].joined(separator: "|")
    }

    private var isLibraryEmpty: Bool {
        manager.activeProfileState.library.isEmpty && manager.picks.saved.isEmpty
    }

    private var videos: [LibraryVideo] { LibraryVideo.all(in: manager.picks) }

    private var startPicks: [Title] {
        LibraryThreePlanner.threeToStartWith(
            rankedPool: recommendations.rankedPool,
            pickerSuggestions: recommendations.pickerSuggestions,
            state: manager.activeProfileState
        )
    }

    private var canSurprise: Bool {
        summaries.contains { $0.status != .watched } || videos.contains { $0.status != .watched }
    }

    private var hasActiveFilters: Bool { kindFilter != .all || hasSheetFilters }

    /// What the portrait "Filter" button stands for; the kind has its own chips.
    private var hasSheetFilters: Bool {
        statusFilter != .all
            || genreFilter != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            // The largest iPad is as wide upright as others lying down, but the
            // full bar and six posters are too tight for it.
            let isLargeUpright = proxy.size.width >= 1000 && proxy.size.height > proxy.size.width
            let layout = isLargeUpright ? .portrait : VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("library-top")

                        if isLibraryEmpty {
                            let titles = startPicks, video = manager.picks.notSeenYet
                            LibraryEmptyState(
                                layout: layout,
                                startPicks: titles.prefix(video == nil ? 3 : 2).map { SearchCopy.wideItem($0) }
                                    + [video?.wideItem(eyebrow: "Video")].compactMap { $0 }
                            ) { item in
                                if let title = titles.first(where: { TitleIdentity(title: $0).key == item.id }) {
                                    router.push(title)
                                } else if let video {
                                    router.path.append(.pick(video))
                                }
                            }
                        } else {
                            libraryContent(
                                layout: layout,
                                contentWidth: proxy.size.width - margin * 2
                            )
                        }

                        Color.clear.frame(height: 48)
                    }
                    .padding(.horizontal, margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .background(VesperTheme.pageBackground.ignoresSafeArea())
                .onChange(of: router.scrollToTopSignal) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        scrollProxy.scrollTo("library-top", anchor: .top)
                    }
                }
            }
        }
        .task(id: reloadSignature) {
            await loadLibrary()
        }
        .task(id: displaySignature) {
            refreshDisplayed()
        }
        .onChange(of: reloadSignature, initial: true) { _, _ in
            refreshThree()
        }
        .task(id: recommendationKey) {
            let settings = manager.settings
            await recommendations.load(
                profileID: manager.activeProfileID,
                state: manager.activeProfileState,
                service: container.recommendationService,
                tmdbKey: settings.tmdbAPIKey,
                tmdbBaseURL: container.tmdbClient.baseURL.absoluteString
            )
        }
        .sheet(isPresented: $showsFilterSheet) {
            LibraryFilterSheet(
                statusFilter: $statusFilter,
                genreFilter: $genreFilter,
                sort: $sort,
                searchText: $searchText,
                genreOptions: genreOptions,
                onReset: { resetFilters() },
                onClose: { showsFilterSheet = false }
            )
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func libraryContent(layout: VesperLayoutClass, contentWidth: CGFloat) -> some View {
        // Clear of the navigation bar, also when nothing is waiting below it.
        Color.clear.frame(height: layout == .compact ? 104 : 112)
        threeSection(layout: layout)

        if layout == .compact {
            LibraryPortraitBar(
                kindFilter: $kindFilter,
                hasActiveFilters: hasSheetFilters,
                canSurprise: canSurprise,
                onOpenFilters: { showsFilterSheet = true },
                onSurprise: { surpriseMe() }
            )
            .padding(.top, hasThree ? 28 : 0)
        } else if layout == .landscape {
            if showsSearchField {
                LibrarySearchField(text: $searchText, isFocused: $landscapeSearchFocused)
                    .frame(maxWidth: 420)
                    .padding(.top, hasThree ? 20 : 0)
                    .onAppear { landscapeSearchFocused = true }
            }
            LibraryLandscapeBar(
                kindFilter: $kindFilter,
                statusFilter: $statusFilter,
                genreFilter: $genreFilter,
                sort: $sort,
                genreOptions: genreOptions,
                hasActiveFilters: hasActiveFilters,
                showsSearchField: showsSearchField,
                canSurprise: canSurprise,
                onToggleSearch: {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showsSearchField.toggle()
                    }
                    if !showsSearchField {
                        landscapeSearchFocused = false
                    }
                },
                onReset: { resetFilters() },
                onSurprise: { surpriseMe() }
            )
            .padding(.top, showsSearchField ? 12 : (hasThree ? 46 : 0))
        } else {
            LibraryPortraitBar(
                kindFilter: $kindFilter,
                hasActiveFilters: hasSheetFilters,
                canSurprise: canSurprise,
                onOpenFilters: { showsFilterSheet = true },
                onSurprise: { surpriseMe() }
            )
            .padding(.top, hasThree ? 58 : 0)
        }

        posterGrid(layout: layout, contentWidth: contentWidth)
            .padding(.top, 28)
    }

    private var hasThree: Bool {
        !threeSession.picks.isEmpty || manager.picks.savedForLater != nil
    }

    @ViewBuilder
    private func threeSection(layout: VesperLayoutClass) -> some View {
        // A saved video takes the third place while one is waiting.
        let video = manager.picks.savedForLater
        let picks = Array(threeSession.picks.prefix(video == nil ? 3 : 2))
        if !picks.isEmpty || video != nil {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: VesperThree.heading(
                    "Three you saved for later",
                    count: picks.count + (video == nil ? 0 : 1)
                ))
                VesperWideCardRow(
                    items: picks.map { LibraryThreeCopy.item($0) }
                        + [video?.wideItem(eyebrow: "From Picks")].compactMap { $0 },
                    layout: layout
                ) { item in
                    if let pick = picks.first(where: { $0.identityKey == item.id }) {
                        router.push(pick.title)
                    } else if let video {
                        router.path.append(.pick(video))
                    }
                }
            }
        }
    }

    private func gridSizing(layout: VesperLayoutClass, contentWidth: CGFloat) -> (columns: Int, gap: CGFloat) {
        switch layout {
        case .landscape: return (6, 22.8)
        case .portrait: return (4, 22)
        case .compact: return (max(2, min(5, Int((contentWidth + 14) / 164))), 14)
        }
    }

    @ViewBuilder
    private func posterGrid(layout: VesperLayoutClass, contentWidth: CGFloat) -> some View {
        let sizing = gridSizing(layout: layout, contentWidth: contentWidth)
        let columnCount = sizing.columns
        let gap = sizing.gap

        if isLoading && displayed.isEmpty {
            HStack(spacing: 10) {
                ProgressView().tint(VesperTheme.accent)
                Text("Loading your Library…")
                    .font(.system(size: 15))
                    .foregroundStyle(VesperTheme.onDarkSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
        } else if displayed.isEmpty {
            VStack(spacing: 12) {
                VesperEmptyState(
                    systemImage: "line.3.horizontal.decrease.circle",
                    title: kindFilter == .videos && videos.isEmpty ? "No videos saved yet" : "Nothing matches your filters",
                    message: kindFilter == .videos && videos.isEmpty
                        ? "Tap + on a video in Picks and it waits here."
                        : "You saved \(savedCount). Clear the filters or try a different search.",
                    actionTitle: "Reset filters",
                    action: { resetFilters() }
                )
            }
            .padding(.top, 20)
        } else {
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: gap, alignment: .top),
                count: columnCount
            )
            LazyVGrid(columns: columns, alignment: .leading, spacing: 30) {
                ForEach(displayed) { entry in
                    switch entry {
                    case .title(let summary): titlePoster(summary)
                    case .video(let item): videoPoster(item)
                    }
                }
            }
        }
    }

    private var savedCount: String {
        let titles = "\(summaries.count) \(summaries.count == 1 ? "Title" : "Titles")"
        let videos = "\(videos.count) \(videos.count == 1 ? "video" : "videos")"
        if self.videos.isEmpty { return titles }
        return summaries.isEmpty ? videos : "\(titles) and \(videos)"
    }

    private func titlePoster(_ summary: LibraryItemSummary) -> some View {
        Button {
            open(summary)
        } label: {
            LibraryPosterCard(summary: summary)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                router.push(summary.item.title)
            } label: {
                Label("Details", systemImage: "info.circle")
            }
            if summary.status != .watched {
                Button {
                    markWatched(summary.item.title)
                } label: {
                    Label("Mark watched", systemImage: "checkmark.circle")
                }
            }
            Button(role: .destructive) {
                removeFromLibrary(summary.item)
            } label: {
                Label("Remove from Library", systemImage: "trash")
            }
        }
    }

    private func videoPoster(_ item: LibraryVideo) -> some View {
        Button {
            router.path.append(.pick(item.video))
        } label: {
            LibraryVideoCard(item: item)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Play", systemImage: "play") { router.path.append(.pickPlayer(item.video)) }
            Button("Details", systemImage: "info.circle") { router.path.append(.pick(item.video)) }
            Button("Remove from Library", systemImage: "trash", role: .destructive) {
                container.picks.setSaved(false, item.video)
            }
        }
    }

    // MARK: - Loading

    private func loadLibrary() async {
        guard let profileID = manager.activeProfileID else {
            summaries = []
            genreOptions = []
            isLoading = false
            refreshDisplayed()
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let state = manager.activeProfileState
        let items = state.library
        let now = Date()

        if items.isEmpty {
            summaries = []
            genreOptions = []
            isLoading = false
            refreshDisplayed()
            return
        }
        if summaries.isEmpty {
            isLoading = true
        }

        let service = container.recommendationService
        // Phase 1: cached airing info + cached taste fit render immediately.
        async let cachedAiringTask = service.cachedAiringInfo(profileID: profileID, now: now)
        async let bestMatchTask = service.bestMatchScores(profileID: profileID, state: state, now: now)
        let (cachedAiring, bestScores) = await (cachedAiringTask, bestMatchTask)
        guard !Task.isCancelled, generation == loadGeneration else { return }

        var computed = await computeSummaries(
            items: items,
            state: state,
            airing: cachedAiring,
            bestScores: bestScores,
            now: now
        )
        guard !Task.isCancelled, generation == loadGeneration else { return }
        applySummaries(computed, items: items)

        // Phase 2: refresh a bounded batch of series airing info quietly.
        let seriesTitles = prioritizedSeriesTitles(from: items, state: state)
        guard !seriesTitles.isEmpty else { return }
        let refreshedAiring = await service.loadAiringInfo(
            profileID: profileID,
            titles: seriesTitles,
            now: now,
            maxNewFetches: 24
        )
        guard !Task.isCancelled, generation == loadGeneration else { return }
        let mergedAiring = cachedAiring.merging(refreshedAiring) { _, new in new }
        if mergedAiring != cachedAiring {
            computed = await computeSummaries(
                items: items,
                state: state,
                airing: mergedAiring,
                bestScores: bestScores,
                now: now
            )
            guard !Task.isCancelled, generation == loadGeneration else { return }
            applySummaries(computed, items: items)
        }
    }

    private func computeSummaries(
        items: [LibraryItem],
        state: ProfileState,
        airing: [String: SeriesAiringInfo],
        bestScores: [String: Double],
        now: Date
    ) async -> [LibraryItemSummary] {
        let context = LibraryIntelligence.Context(
            profileState: state,
            airing: airing,
            bestMatch: bestScores
        )
        return await Task.detached(priority: .userInitiated) {
            LibraryIntelligence.summaries(items: items, context: context, now: now)
        }.value
    }

    private func applySummaries(_ newSummaries: [LibraryItemSummary], items: [LibraryItem]) {
        summaries = newSummaries
        genreOptions = LibraryIntelligence.availableGenres(items: items)
        if let genre = genreFilter, !genreOptions.contains(genre) {
            genreFilter = nil
        }
        isLoading = false
        refreshDisplayed()
    }

    private func refreshDisplayed() {
        let filtered = LibraryIntelligence.filter(
            summaries: summaries,
            kind: kindFilter,
            status: statusFilter,
            genre: genreFilter,
            searchText: searchText
        )
        displayed = LibraryMix.entries(
            titles: LibraryIntelligence.sort(filtered, by: sort),
            videos: videos,
            kind: kindFilter,
            status: statusFilter,
            genre: genreFilter,
            searchText: searchText,
            sort: sort
        )
    }

    private func prioritizedSeriesTitles(from items: [LibraryItem], state: ProfileState) -> [Title] {
        var progressDates: [String: Date] = [:]
        for record in state.watchProgress {
            let titleID = record.target.titleID
            if let existing = progressDates[titleID] {
                if record.updatedAt > existing { progressDates[titleID] = record.updatedAt }
            } else {
                progressDates[titleID] = record.updatedAt
            }
        }
        var seen = Set<String>()
        return items
            .filter { $0.title.kind == .series && seen.insert(TitleIdentity(title: $0.title).key).inserted }
            .sorted { lhs, rhs in
                switch (progressDates[lhs.title.id], progressDates[rhs.title.id]) {
                case let (l?, r?) where l != r:
                    return l > r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.addedAt > rhs.addedAt
                }
            }
            .map(\.title)
    }

    // MARK: - Three session

    private func refreshThree() {
        let state = manager.activeProfileState
        let fresh = LibraryThreePlanner.plan(state: state, count: state.picks.savedForLater == nil ? 3 : 2)
        threeSession.update(
            fresh: fresh,
            libraryIdentities: Set(state.library.map { TitleIdentity(title: $0.title).key }),
            profileID: manager.activeProfileID
        )
    }

    // MARK: - Actions

    private func open(_ summary: LibraryItemSummary) {
        router.push(summary.item.title)
    }

    private func surpriseMe() {
        // Every waiting Title and video has the same chance to be the kind.
        let waiting = videos.filter { $0.status != .watched }
        let titleCount = summaries.filter { $0.status != .watched }.count
        if Int.random(in: 0..<max(1, waiting.count + titleCount)) >= titleCount, let video = waiting.randomElement() {
            router.path.append(.pick(video.video))
            return
        }
        guard let pick = LibraryIntelligence.surprisePick(
            summaries: summaries,
            randomUnit: Double.random(in: 0..<1)
        ) else {
            return
        }
        router.push(pick.item.title)
    }

    private func resetFilters() {
        kindFilter = .all
        statusFilter = .all
        genreFilter = nil
        sort = .recentlyAdded
        searchText = ""
    }

    private func markWatched(_ title: Title) {
        Task {
            _ = try? await manager.setRecommendationFeedback(.watched, for: title)
        }
    }

    private func removeFromLibrary(_ item: LibraryItem) {
        Task {
            try? await manager.removeFromLibrary(titleID: item.title.id)
        }
    }
}
