import SwiftUI

struct SearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var query = ""
    @State private var filter: SearchFilter = .all
    @State private var videos: [PickVideo] = []
    /// The query `videos` answers.
    @State private var videosQuery = ""
    @State private var recommendations = HomeRecommendationsLoader()
    @State private var suppressNextQueryChange = false
    @State private var didFocusOnOpen = false
    @FocusState private var isFieldFocused: Bool

    private var loader: SearchLoader { container.searchLoader }
    private var manager: ProfileManager { container.profileManager }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var tmdbKey: String {
        manager.settings.tmdbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchConfigKey: String {
        "\(tmdbKey)|\(manager.settings.tmdbBaseURL)|\(manager.settings.blenderStudioEnabled)|\(manager.activeProfileID?.uuidString ?? "none")"
    }

    private var recommendationKey: String {
        guard let profileID = manager.activeProfileID else { return "none" }
        return [
            profileID.uuidString,
            RecommendationFingerprint.make(profileID: profileID, state: manager.activeProfileState),
            manager.settings.tmdbAPIKey,
            manager.settings.tmdbBaseURL
        ].joined(separator: "|")
    }

    private var recents: [String] { manager.recentSearches }

    private var threePicks: [Title] {
        let state = manager.activeProfileState
        let ranked = SearchThreePlanner.threeYouHaventSeen(
            from: recommendations.rankedPool,
            state: state
        )
        if !ranked.isEmpty { return ranked.map(\.title) }
        return SearchThreePlanner.threeYouHaventSeen(
            from: recommendations.pickerSuggestions,
            state: state
        )
    }

    private var orderedResults: [Title] {
        let queryForOrder = loader.completedQuery.isEmpty ? trimmedQuery : loader.completedQuery
        return SearchRanking.bestMatchFirst(loader.results, for: queryForOrder)
    }

    private var filteredResults: [Title] {
        orderedResults.filter { filter.matches($0) }
    }

    private var knownTitles: [Title] {
        var titles = manager.library.map(\.title)
        titles += manager.activeProfileState.watchedTitles
        titles += recommendations.rankedPool.map(\.title)
        return titles
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("search-top")

                        searchField
                            .padding(.top, layout == .compact ? 96 : 104)

                        if trimmedQuery.isEmpty {
                            idleContent(layout: layout)
                        } else {
                            activeContent(layout: layout, width: proxy.size.width - margin * 2)
                        }

                        Color.clear.frame(height: 48)
                    }
                    .padding(.horizontal, margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .background(VesperTheme.pageBackground.ignoresSafeArea())
                .onChange(of: router.scrollToTopSignal) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        scrollProxy.scrollTo("search-top", anchor: .top)
                    }
                }
            }
        }
        .onChange(of: query) { _, newValue in
            if suppressNextQueryChange {
                suppressNextQueryChange = false
                return
            }
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                loader.clear()
            } else {
                loader.queryChanged(newValue)
            }
        }
        .task(id: trimmedQuery) {
            await searchVideos()
        }
        .task(id: searchConfigKey) {
            if trimmedQuery.isEmpty {
                loader.clear()
            } else {
                loader.submit(trimmedQuery)
            }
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
        .task {
            guard !didFocusOnOpen else { return }
            didFocusOnOpen = true
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            isFieldFocused = true
        }
    }

    // MARK: - Field

    private var searchField: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white)

            TextField(
                "",
                text: $query,
                prompt: Text("Films, series and videos")
                    .foregroundStyle(Color.white.opacity(0.72))
            )
            .font(.system(size: 22, weight: trimmedQuery.isEmpty ? .regular : .semibold))
            .foregroundStyle(.white)
            .tint(VesperTheme.accent)
            .focused($isFieldFocused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit {
                submitQuery(trimmedQuery)
            }
            .accessibilityLabel("Search films, series and videos")

            if !query.isEmpty {
                Button {
                    clearQuery()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 10)
        .frame(minHeight: 64)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.12))
        )
    }

    // MARK: - Idle (empty query)

    @ViewBuilder
    private func idleContent(layout: VesperLayoutClass) -> some View {
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "You searched for")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        Button {
                            Task { try? await manager.clearRecentSearches() }
                        } label: {
                            Text("Clear all")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(VesperTheme.textSecondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear all recent searches")
                        .padding(.trailing, -4)
                    }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(recents, id: \.self) { term in
                            recentChip(term)
                        }
                    }
                }
                .scrollClipDisabled()
            }
            .padding(.top, layout == .landscape ? 44 : 48)

            threeSection(layout: layout)
                .padding(.top, layout == .landscape ? 56 : 64)
        } else {
            threeSection(layout: layout)
                .padding(.top, 48)
        }
    }

    private func recentChip(_ term: String) -> some View {
        Button {
            submitQuery(term)
        } label: {
            Text(term)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .frame(minHeight: 48)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.10))
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search for \(term)")
        .contextMenu {
            Button(role: .destructive) {
                Task { try? await manager.removeRecentSearch(term) }
            } label: {
                Label("Remove from recent searches", systemImage: "trash")
            }
        }
    }

    // MARK: - Three you haven't seen

    @ViewBuilder
    private func threeSection(layout: VesperLayoutClass) -> some View {
        // One of the three is a video, once there are Picks to take it from.
        let video = manager.picks.notSeenYet
        let picks = Array(threePicks.prefix(video == nil ? 3 : 2))
        if !picks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: VesperThree.heading(
                    "Three you haven’t seen",
                    count: picks.count + (video == nil ? 0 : 1)
                ))
                VesperWideCardRow(
                    items: picks.map { SearchCopy.wideItem($0) }
                        + [video?.wideItem(eyebrow: "Video")].compactMap { $0 },
                    layout: layout,
                    imageAspectRatio: 16.0 / 9.0
                ) { item in
                    if let title = picks.first(where: { TitleIdentity(title: $0).key == item.id }) {
                        router.push(title)
                    } else if let video {
                        router.path.append(.pick(video))
                    }
                }
            }
        }
    }

    // MARK: - Active query

    @ViewBuilder
    private func activeContent(layout: VesperLayoutClass, width: CGFloat) -> some View {
        if !loader.results.isEmpty || !videos.isEmpty {
            filterRow
                .padding(.top, layout == .landscape ? 20 : 24)

            VStack(alignment: .leading, spacing: layout == .landscape ? 40 : 44) {
                if filter == .videos {
                    if videos.isEmpty {
                        emptySection(layout: layout)
                    } else {
                        videosSection(videos, layout: layout, width: width)
                    }
                } else if !filteredResults.isEmpty {
                    resultsSection(layout: layout, width: width)
                } else {
                    titlesMissingSection(layout: layout)
                    if filter == .all { videosSection(videos, layout: layout, width: width) }
                }
            }
            .padding(.top, layout == .landscape ? 30 : 36)
        } else if let errorMessage = loader.errorMessage {
            errorSection(layout: layout, errorMessage: errorMessage)
                .padding(.top, layout == .landscape ? 48 : 52)
        } else if loader.isSearching || !loader.hasCompleted {
            searchingLine
                .padding(.top, 36)
        } else if loader.hasCompleted {
            if loader.tmdbUnavailable {
                unavailableSection(
                    layout: layout,
                    errorMessage: "TMDB did not answer",
                    isOffline: loader.failureIsOffline
                )
                .padding(.top, layout == .landscape ? 48 : 52)
            } else {
                emptySection(layout: layout)
                    .padding(.top, layout == .landscape ? 48 : 52)
                threeSection(layout: layout)
                    .padding(.top, layout == .landscape ? 94 : 90)
            }
        }
    }

    /// Videos were found. Films and series are still being looked for, did not
    /// answer, or there are none.
    @ViewBuilder
    private func titlesMissingSection(layout: VesperLayoutClass) -> some View {
        if let errorMessage = loader.errorMessage {
            errorSection(layout: layout, errorMessage: errorMessage)
        } else if loader.isSearching || !loader.hasCompleted {
            searchingLine
        } else if loader.tmdbUnavailable, loader.results.isEmpty {
            errorSection(layout: layout, errorMessage: "TMDB did not answer")
        } else if filter != .all {
            emptySection(layout: layout)
        }
    }

    private var searchingLine: some View {
        HStack(spacing: 10) {
            ProgressView()
                .tint(VesperTheme.accent)
            Text("Searching…")
                .font(.system(size: 15))
                .foregroundStyle(VesperTheme.onDarkSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func videosSection(_ videos: [PickVideo], layout: VesperLayoutClass, width: CGFloat) -> some View {
        if !videos.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Videos")
                resultsGrid(layout: layout) {
                    ForEach(videos) { video in
                        Button {
                            openVideo(video)
                        } label: {
                            SearchVideoResultCard(video: video)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { PickMenu(video: video) }
                    }
                }
            }
        }
    }

    /// How many small cards stand side by side.
    private func columnCount(layout: VesperLayoutClass, width: CGFloat) -> Int {
        let (minimum, spacing) = smallCard(layout)
        return max(1, Int((width + spacing) / (minimum + spacing)))
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            ForEach(SearchFilter.allCases) { option in
                VesperFilterChip(
                    title: option.title,
                    isSelected: filter == option
                ) {
                    filter = option
                }
            }
        }
    }

    @ViewBuilder
    private func resultsSection(layout: VesperLayoutClass, width: CGFloat) -> some View {
        let results = filteredResults
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Films and series")

            if layout == .landscape, let featured = results.first {
                let columns = max(3, Int((width + 22) / 262))
                let small = (width - 22 * CGFloat(columns - 1)) / CGFloat(columns)
                let beside = Array(results.dropFirst().prefix(columns - 2))
                HStack(alignment: .top, spacing: 22) {
                    Button {
                        openTitle(featured)
                    } label: {
                        SearchFeaturedResultCard(
                            title: featured,
                            layout: .landscape,
                            fixedWidth: small * 2 + 22
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(featured.name), \(SearchCopy.facts(featured))")

                    ForEach(beside) { side in
                        Button {
                            openTitle(side)
                        } label: {
                            SearchSmallResultCard(title: side, fixedWidth: small)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(side.name), \(SearchCopy.facts(side))")
                    }
                    Spacer(minLength: 0)
                }

                let rest = Array(results.dropFirst(1 + beside.count))
                videosAndMore(rest, layout: layout, width: width)
                    .padding(.top, 10)
            } else if let featured = results.first {
                Button {
                    openTitle(featured)
                } label: {
                    SearchFeaturedResultCard(title: featured, layout: layout)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(featured.name), \(SearchCopy.facts(featured))")

                let columns = columnCount(layout: layout, width: width)
                let firstRow = Array(results.dropFirst().prefix(columns))
                if !firstRow.isEmpty {
                    smallResultsGrid(firstRow, layout: layout)
                        .padding(.top, 8)
                }
                videosAndMore(Array(results.dropFirst(1 + firstRow.count)), layout: layout, width: width)
                    .padding(.top, 10)
            }
        }
    }

    /// One row of videos high up on the page, then the other Titles.
    @ViewBuilder
    private func videosAndMore(_ rest: [Title], layout: VesperLayoutClass, width: CGFloat) -> some View {
        let row = filter == .all ? Array(videos.prefix(columnCount(layout: layout, width: width))) : []
        VStack(alignment: .leading, spacing: 36) {
            videosSection(row, layout: layout, width: width)
            if !rest.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    if !row.isEmpty { VesperSectionHeading(title: "More films and series") }
                    smallResultsGrid(rest, layout: layout)
                }
            }
        }
        .padding(.top, row.isEmpty ? 0 : 16)
    }

    private func smallCard(_ layout: VesperLayoutClass) -> (minimum: CGFloat, spacing: CGFloat) {
        switch layout {
        case .landscape: return (240, 22)
        case .portrait: return (200, 17)
        case .compact: return (140, 14)
        }
    }

    private func resultsGrid<Content: View>(
        layout: VesperLayoutClass, @ViewBuilder content: () -> Content
    ) -> some View {
        let (minimum, spacing) = smallCard(layout)
        let columns = [GridItem(.adaptive(minimum: minimum, maximum: 300), spacing: spacing, alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 24, content: content)
    }

    private func smallResultsGrid(_ results: [Title], layout: VesperLayoutClass) -> some View {
        resultsGrid(layout: layout) {
            ForEach(results) { title in
                Button {
                    openTitle(title)
                } label: {
                    SearchSmallResultCard(title: title)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title.name), \(SearchCopy.facts(title))")
            }
        }
    }

    @ViewBuilder
    private func emptySection(layout: VesperLayoutClass) -> some View {
        let suggestion = SearchSuggestion.suggestion(
            for: trimmedQuery,
            recentSearches: recents,
            knownTitles: knownTitles
        )
        if let copy = SearchEmptyStateBuilder.copy(
            query: trimmedQuery,
            filter: filter,
            totalResultCount: loader.results.count + videos.count,
            isOffline: loader.failureIsOffline,
            errorMessage: nil,
            suggestion: suggestion
        ) {
            SearchEmptyStateView(
                copy: copy,
                layout: layout,
                onSuggestion: { suggestion in
                    submitQuery(suggestion)
                },
                onAction: {
                    if copy.style == .filtered {
                        filter = .all
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func errorSection(layout: VesperLayoutClass, errorMessage: String) -> some View {
        unavailableSection(
            layout: layout,
            errorMessage: errorMessage,
            isOffline: loader.failureIsOffline
        )
    }

    @ViewBuilder
    private func unavailableSection(
        layout: VesperLayoutClass,
        errorMessage: String,
        isOffline: Bool
    ) -> some View {
        if let copy = SearchEmptyStateBuilder.copy(
            query: trimmedQuery,
            filter: filter,
            totalResultCount: 0,
            isOffline: isOffline,
            errorMessage: errorMessage,
            suggestion: nil
        ) {
            SearchEmptyStateView(
                copy: copy,
                layout: layout,
                onAction: {
                    loader.retry()
                }
            )
        }
    }

    // MARK: - Actions

    private func submitQuery(_ raw: String) {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        if query != term {
            suppressNextQueryChange = true
            query = term
        }
        filter = .all
        loader.submit(term)
        isFieldFocused = true
        Task { try? await manager.recordRecentSearch(term) }
    }

    private func clearQuery() {
        suppressNextQueryChange = false
        query = ""
        filter = .all
        loader.clear()
        isFieldFocused = true
    }

    private func searchVideos() async {
        let term = trimmedQuery
        guard !term.isEmpty else {
            videos = []
            videosQuery = ""
            return
        }
        guard term != videosQuery else { return }
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        let found = await container.picks.search(term)
        guard !Task.isCancelled else { return }
        videos = found
        videosQuery = term
    }

    private func openVideo(_ video: PickVideo) {
        let term = trimmedQuery
        Task { try? await manager.recordRecentSearch(term) }
        router.path.append(.pick(video))
    }

    private func openTitle(_ title: Title) {
        let term = trimmedQuery
        if !term.isEmpty {
            Task { try? await manager.recordRecentSearch(term) }
        }
        router.push(title)
    }
}
