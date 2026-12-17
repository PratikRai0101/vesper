import SwiftUI

struct LibraryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var kindFilter: LibraryFilter = .all
    @State private var statusFilter: LibraryStatusFilter = .all
    @State private var sort: LibrarySort = .bestMatch
    @State private var genreFilter: String?
    @State private var searchText = ""

    @State private var summaries: [LibraryItemSummary] = []
    @State private var displayed: [LibraryItemSummary] = []
    @State private var genreOptions: [String] = []
    @State private var isLoading = true
    @State private var loadGeneration = 0

    private var profileManager: ProfileManager { container.profileManager }

    // MARK: - Reload keys

    private var reloadSignature: String {
        guard let profileID = profileManager.activeProfileID else { return "none" }
        let state = profileManager.activeProfileState
        let settings = profileManager.settings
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

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                controls

                if isLoading && summaries.isEmpty {
                    loadingState
                } else if displayed.isEmpty {
                    if summaries.isEmpty {
                        VesperEmptyState(
                            systemImage: "rectangle.stack",
                            title: "Your Library is empty",
                            message: "Add Titles to your Library from any Title detail page. Each Profile keeps its own Library, Watch Progress, and playback preferences.",
                            actionTitle: "Find Titles in Search",
                            action: { router.open(.search) }
                        )
                        .padding(.top, 24)
                    } else {
                        VesperEmptyState(
                            systemImage: "line.3.horizontal.decrease.circle",
                            title: "No Titles match your filters",
                            message: "Your Library has \(summaries.count) \(summaries.count == 1 ? "Title" : "Titles") saved. Clear the filters or try a different search.",
                            actionTitle: "Reset Filters",
                            action: resetFilters
                        )
                        .padding(.top, 24)
                    }
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 156), spacing: 18, alignment: .top)],
                        alignment: .leading,
                        spacing: 24
                    ) {
                        ForEach(displayed) { summary in
                            Button {
                                router.push(summary.item.title)
                            } label: {
                                LibraryPosterCard(summary: summary)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    router.push(summary.item.title)
                                } label: {
                                    Label("Open Title", systemImage: "info.circle")
                                }
                                if summary.status != .watched {
                                    Button {
                                        markWatched(summary.item.title)
                                    } label: {
                                        Label("Mark Watched", systemImage: "checkmark.circle")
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
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reloadSignature) {
            await loadLibrary()
        }
        .task(id: displaySignature) {
            refreshDisplayed()
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                searchField
                    .frame(maxWidth: 420)

                Spacer(minLength: 8)

                Button {
                    surpriseMe()
                } label: {
                    Label("Surprise Me", systemImage: "shuffle")
                }
                .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.accent))
                .disabled(summaries.filter { $0.status != .watched }.isEmpty)
                .accessibilityLabel("Surprise Me, pick a random unwatched Title")
            }

            HStack(alignment: .center, spacing: 12) {
                Picker("Kind", selection: $kindFilter) {
                    ForEach(LibraryFilter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
                .tint(VesperTheme.accent)
                .accessibilityLabel("Filter by kind")

                Spacer(minLength: 8)

                Text("\(displayed.count) \(displayed.count == 1 ? "Title" : "Titles")")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryStatusFilter.allCases) { option in
                        VesperFilterChip(
                            title: option.title,
                            isSelected: statusFilter == option
                        ) {
                            statusFilter = option
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityLabel("Filter by watch status")

            HStack(alignment: .center, spacing: 10) {
                genreMenu
                sortMenu

                if hasActiveFilters {
                    Button("Reset Filters") {
                        resetFilters()
                    }
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.accent)
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VesperTheme.textTertiary)
            TextField("Search your Library", text: $searchText)
                .font(VesperFont.body)
                .foregroundStyle(VesperTheme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("Search your Library")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(VesperTheme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private var genreMenu: some View {
        Menu {
            Button {
                genreFilter = nil
            } label: {
                if genreFilter == nil {
                    Label("All Genres", systemImage: "checkmark")
                } else {
                    Text("All Genres")
                }
            }
            if !genreOptions.isEmpty {
                Divider()
                ForEach(genreOptions, id: \.self) { genre in
                    Button {
                        genreFilter = genre
                    } label: {
                        if genreFilter == genre {
                            Label(genre, systemImage: "checkmark")
                        } else {
                            Text(genre)
                        }
                    }
                }
            }
        } label: {
            controlPill(
                systemImage: "tag",
                title: genreFilter ?? "All Genres"
            )
        }
        .accessibilityLabel("Filter by genre")
    }

    private var sortMenu: some View {
        Menu {
            ForEach(LibrarySort.allCases) { option in
                Button {
                    sort = option
                } label: {
                    Label(
                        option.title,
                        systemImage: sort == option ? "checkmark" : option.systemImage
                    )
                }
            }
        } label: {
            controlPill(systemImage: "arrow.up.arrow.down", title: sort.shortTitle)
        }
        .accessibilityLabel("Sort Library, currently \(sort.title)")
    }

    private func controlPill(systemImage: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(VesperFont.callout)
                .lineLimit(1)
        }
        .foregroundStyle(VesperTheme.textPrimary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private var hasActiveFilters: Bool {
        kindFilter != .all
            || statusFilter != .all
            || genreFilter != nil
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView().tint(VesperTheme.accent)
            Text("Loading your Library…")
                .font(VesperFont.callout)
                .foregroundStyle(VesperTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: - Loading

    private func loadLibrary() async {
        guard let profileID = profileManager.activeProfileID else {
            summaries = []
            displayed = []
            genreOptions = []
            isLoading = false
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let state = profileManager.activeProfileState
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

    // MARK: - Actions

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
        searchText = ""
    }

    private func markWatched(_ title: Title) {
        Task {
            _ = try? await profileManager.setRecommendationFeedback(.watched, for: title)
        }
    }

    private func removeFromLibrary(_ item: LibraryItem) {
        Task {
            try? await profileManager.removeFromLibrary(titleID: item.title.id)
        }
    }
}

// MARK: - Library poster card

private struct LibraryPosterCard: View {
    let summary: LibraryItemSummary

    private var title: Title { summary.item.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                AsyncPosterImage(path: title.posterPath, size: "w342", cornerRadius: 12)

                VStack(alignment: .leading, spacing: 4) {
                    if let newEpisodeText = summary.newEpisodeText {
                        VesperBadge(text: newEpisodeText, tint: VesperTheme.info, onArtwork: true)
                    }
                    if let upcomingText = summary.upcomingText {
                        VesperBadge(text: upcomingText, systemImage: "calendar", tint: VesperTheme.warning, onArtwork: true)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if let progress = summary.progressFraction {
                    VStack {
                        Spacer()
                        VesperProgressBar(value: progress, height: 4)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                    }
                }
            }

            Text(title.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(summary.status.title)
                    .font(VesperFont.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let rating = title.rating, rating > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(String(format: "%.1f", rating))
                            .font(VesperFont.caption.monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundStyle(VesperTheme.warning)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var statusColor: Color {
        switch summary.status {
        case .watching: return VesperTheme.accent
        case .watched: return VesperTheme.success
        case .notStarted: return VesperTheme.textTertiary
        }
    }

    private var accessibilityText: String {
        var parts: [String] = [
            title.name,
            title.kind == .movie ? "Movie" : "Series",
            summary.status.title
        ]
        if let newEpisodeText = summary.newEpisodeText {
            parts.append(newEpisodeText)
        }
        if let upcomingText = summary.upcomingText {
            parts.append(upcomingText)
        }
        if let progress = summary.progressFraction {
            parts.append("\(Int((progress * 100).rounded())) percent watched")
        }
        if let year = VesperFormat.year(from: title.releaseDate) {
            parts.append(year)
        }
        return parts.joined(separator: ", ")
    }
}
