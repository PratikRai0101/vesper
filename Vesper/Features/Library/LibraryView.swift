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
    @State private var displayed: [LibraryItemSummary] = []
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
            String(summaries.count)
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
        manager.activeProfileState.library.isEmpty
    }

    private var startPicks: [Title] {
        LibraryThreePlanner.threeToStartWith(
            rankedPool: recommendations.rankedPool,
            pickerSuggestions: recommendations.pickerSuggestions,
            state: manager.activeProfileState
        )
    }

    private var canSurprise: Bool {
        summaries.contains { $0.status != .watched }
    }

    private var hasActiveFilters: Bool {
        kindFilter != .all
            || statusFilter != .all
            || genreFilter != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("library-top")

                        if isLibraryEmpty {
                            LibraryEmptyState(layout: layout, startPicks: startPicks) { title in
                                router.push(title)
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
        threeSection(layout: layout)
            .padding(.top, layout == .compact ? 104 : 112)

        if layout == .compact {
            LibraryPortraitBar(
                kindFilter: $kindFilter,
                hasActiveFilters: hasActiveFilters,
                canSurprise: canSurprise,
                onOpenFilters: { showsFilterSheet = true },
                onSurprise: { surpriseMe() }
            )
            .padding(.top, 28)
        } else if layout == .landscape {
            if showsSearchField {
                LibrarySearchField(text: $searchText, isFocused: $landscapeSearchFocused)
                    .frame(maxWidth: 420)
                    .padding(.top, 20)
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
            .padding(.top, showsSearchField ? 12 : 46)
        } else {
            LibraryPortraitBar(
                kindFilter: $kindFilter,
                hasActiveFilters: hasActiveFilters,
                canSurprise: canSurprise,
                onOpenFilters: { showsFilterSheet = true },
                onSurprise: { surpriseMe() }
            )
            .padding(.top, 58)
        }

        posterGrid(layout: layout, contentWidth: contentWidth)
            .padding(.top, 28)
    }

    @ViewBuilder
    private func threeSection(layout: VesperLayoutClass) -> some View {
        let picks = threeSession.picks
        if !picks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Three you saved for later")
                VesperWideCardRow(
                    items: picks.map { LibraryThreeCopy.item($0) },
                    layout: layout,
                    imageAspectRatio: layout == .landscape ? 352.0 / 180.0 : 16.0 / 9.0
                ) { item in
                    if let pick = picks.first(where: { $0.identityKey == item.id }) {
                        router.push(pick.title)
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

        if isLoading && summaries.isEmpty {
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
                    title: "No Titles match your filters",
                    message: "Your Library has \(summaries.count) \(summaries.count == 1 ? "Title" : "Titles") saved. Clear the filters or try a different search.",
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
                ForEach(displayed) { summary in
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
            }
        }
    }

    // MARK: - Loading

    private func loadLibrary() async {
        guard let profileID = manager.activeProfileID else {
            summaries = []
            displayed = []
            genreOptions = []
            isLoading = false
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let state = manager.activeProfileState
        let items = state.library
        let now = Date()

        if items.isEmpty {
            summaries = []
            displayed = []
            genreOptions = []
            isLoading = false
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
        displayed = LibraryIntelligence.sort(filtered, by: sort)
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
        let fresh = LibraryThreePlanner.plan(state: state)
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
