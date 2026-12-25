import SwiftUI

struct SearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var query = ""
    @State private var filter: SearchFilter = .all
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
                .scrollDismissesKeyboard(.interactively)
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
        let picks = threePicks
        if !picks.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Three you haven’t seen")
                VesperWideCardRow(
                    items: picks.map { SearchCopy.wideItem($0) },
                    layout: layout,
                    imageAspectRatio: 16.0 / 9.0
                ) { item in
                    if let title = picks.first(where: { TitleIdentity(title: $0).key == item.id }) {
                        router.push(title)
                    }
                }
            }
        }
    }

    // MARK: - Active query

    @ViewBuilder
    private func activeContent(layout: VesperLayoutClass, width: CGFloat) -> some View {
        if !loader.results.isEmpty {
            filterRow
                .padding(.top, layout == .landscape ? 20 : 24)

            if filteredResults.isEmpty {
                emptySection(layout: layout)
                    .padding(.top, layout == .landscape ? 30 : 36)
                threeSection(layout: layout)
                    .padding(.top, 56)
            } else {
                resultsSection(layout: layout, width: width)
                    .padding(.top, layout == .landscape ? 30 : 36)
            }
        } else if let errorMessage = loader.errorMessage {
            errorSection(layout: layout, errorMessage: errorMessage)
                .padding(.top, layout == .landscape ? 48 : 52)
        } else if loader.isSearching || !loader.hasCompleted {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(VesperTheme.accent)
                Text("Searching…")
                    .font(.system(size: 15))
                    .foregroundStyle(VesperTheme.onDarkSecondary)
            }
            .padding(.top, 36)
            .accessibilityElement(children: .combine)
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
                if !rest.isEmpty {
                    smallResultsGrid(rest, layout: layout, width: width)
                        .padding(.top, 10)
                }
            } else if let featured = results.first {
                Button {
                    openTitle(featured)
                } label: {
                    SearchFeaturedResultCard(title: featured, layout: layout)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(featured.name), \(SearchCopy.facts(featured))")

                let rest = Array(results.dropFirst())
                if !rest.isEmpty {
                    smallResultsGrid(rest, layout: layout, width: width)
                        .padding(.top, 8)
                }
            }
        }
    }

    private func smallResultsGrid(_ results: [Title], layout: VesperLayoutClass, width: CGFloat) -> some View {
        let minimum: CGFloat = layout == .portrait ? 200 : (layout == .compact ? 140 : 240)
        let spacing: CGFloat = layout == .portrait ? 17 : (layout == .compact ? 14 : 22)
        let columns = [GridItem(.adaptive(minimum: minimum, maximum: 300), spacing: spacing, alignment: .top)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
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
            totalResultCount: loader.results.count,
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

    private func openTitle(_ title: Title) {
        let term = trimmedQuery
        if !term.isEmpty {
            Task { try? await manager.recordRecentSearch(term) }
        }
        router.push(title)
    }
}
