import SwiftUI

// MARK: - For You shelves

/// Personalized Home shelves backed by the on-device recommendation engine.
/// Cached shelves appear instantly, then refresh quietly; failures hide the
/// section without blocking Home or leaving a spinner running.
struct ForYouShelvesView: View {
    /// The Next Up item whose Stream is being looked for.
    var startingID: String?
    let onPlayNextUp: (NextUpItem) -> Void

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var cached: CachedForYouShelves?
    @State private var isLoading = false
    @State private var activeToken = UUID()
    @State private var moreLikeTitle: Title?

    /// Matches the spacing of the Home stack this section sits in.
    private static let sectionSpacing: CGFloat = 28

    private var profileManager: ProfileManager { container.profileManager }

    private struct DisplayModel {
        var nextUp: [NextUpItem] = []
        var shelves: [ForYouShelf] = []
        var pickerSuggestions: [Title] = []
        var showSkeleton = false

        var hasContent: Bool {
            showSkeleton || !nextUp.isEmpty || !shelves.isEmpty || !pickerSuggestions.isEmpty
        }
    }

    // MARK: - Reload keys

    private var reloadKey: String {
        guard let profileID = profileManager.activeProfileID else { return "none" }
        let state = profileManager.activeProfileState
        let settings = profileManager.settings
        return [
            profileID.uuidString,
            RecommendationFingerprint.make(profileID: profileID, state: state),
            settings.tmdbAPIKey,
            settings.tmdbBaseURL
        ].joined(separator: "|")
    }

    private var hasAnyLocalSignals: Bool {
        let state = profileManager.activeProfileState
        return !state.watchProgress.isEmpty
            || !state.library.isEmpty
            || !state.recommendations.feedback.isEmpty
    }

    // MARK: - Body

    var body: some View {
        let display = makeDisplay()
        // A real container, not a Group: SwiftUI never runs `.task` on an empty
        // Group, and this section starts out empty.
        VStack(spacing: 0) {
            if display.showSkeleton {
                ForYouSkeletonView()
            } else if display.hasContent {
                VStack(alignment: .leading, spacing: 28) {
                    if !display.pickerSuggestions.isEmpty {
                        ColdStartPickerCard(
                            suggestions: display.pickerSuggestions,
                            likedKeys: likedKeys,
                            onToggleLike: toggleLiked,
                            onDismiss: dismissPicker
                        )
                    }
                    if !display.nextUp.isEmpty {
                        ForYouNextUpShelf(
                            items: display.nextUp,
                            libraryIDs: libraryIDSet,
                            startingID: startingID,
                            onPlay: onPlayNextUp,
                            onDetails: { router.push($0.series) },
                            onToggleLibrary: toggleLibrary,
                            onMoreLike: { moreLikeTitle = $0 },
                            onNotInterested: notInterested,
                            onMarkWatched: markWatched
                        )
                    }
                    ForEach(display.shelves) { shelf in
                        ForYouShelfRow(
                            shelf: shelf,
                            libraryIDs: libraryIDSet,
                            onSelect: { router.push($0) },
                            onToggleLibrary: toggleLibrary,
                            onMoreLike: { moreLikeTitle = $0 },
                            onNotInterested: notInterested,
                            onMarkWatched: markWatched
                        )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Cancel Home's section spacing while there is nothing to show.
        .padding(.bottom, display.hasContent ? 0 : -Self.sectionSpacing)
        .task(id: reloadKey) {
            await loadShelves()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await loadShelves() }
        }
        .sheet(item: $moreLikeTitle) { title in
            MoreLikeThisSheet(title: title)
        }
    }

    // MARK: - Display derivation

    private var likedKeys: Set<String> {
        Set(
            profileManager.recommendationState.feedback
                .filter { $0.kind == .liked }
                .map(\.titleKey)
        )
    }

    private var libraryIDSet: Set<String> {
        Set(profileManager.library.map(\.title.id))
    }

    private func makeDisplay() -> DisplayModel {
        guard let profileID = profileManager.activeProfileID,
              profileManager.recommendationState.onboarding.isEnabled else {
            return DisplayModel()
        }
        guard let cached, cached.profileID == profileID else {
            let skeleton = isLoading && hasAnyLocalSignals
            return DisplayModel(showSkeleton: skeleton)
        }

        let state = profileManager.activeProfileState
        let exclusions = TasteSignalBuilder.exclusions(from: state)

        let shelves: [ForYouShelf] = cached.shelves.compactMap { shelf in
            let items = shelf.items.filter { item in
                if shelf.kind == .topPicks {
                    return !exclusions.isExcludedFromTopPicks(item.identity)
                }
                return !exclusions.isExcludedFromRecommendations(item.identity)
            }
            guard !items.isEmpty else { return nil }
            var filtered = shelf
            filtered.items = items
            return filtered
        }

        var pickerSuggestions: [Title] = []
        if cached.isColdStart || cached.signalCount < container.recommendationService.config.coldStartSignalThreshold {
            let liveSignals = TasteSignalBuilder.signals(
                from: state,
                now: Date(),
                config: container.recommendationService.config
            )
            let dismissed = state.recommendations.onboarding.isPickerDismissed
            if !dismissed && liveSignals.count < container.recommendationService.config.coldStartSignalThreshold {
                pickerSuggestions = cached.pickerSuggestions.filter {
                    !exclusions.isExcludedFromRecommendations(TitleIdentity(title: $0))
                }
            }
        }

        let nextUp = cached.nextUp.filter { item in
            if state.recommendations.feedback.contains(where: {
                $0.titleKey == item.identity.key && $0.kind == .dismissed
            }) {
                return false
            }
            return true
        }

        return DisplayModel(
            nextUp: nextUp,
            shelves: shelves,
            pickerSuggestions: pickerSuggestions,
            showSkeleton: isLoading && hasAnyLocalSignals
                && nextUp.isEmpty && shelves.isEmpty && pickerSuggestions.isEmpty
        )
    }

    // MARK: - Loading

    private func loadShelves() async {
        guard let profileID = profileManager.activeProfileID else {
            cached = nil
            isLoading = false
            return
        }
        let state = profileManager.activeProfileState
        guard state.recommendations.onboarding.isEnabled else {
            cached = nil
            isLoading = false
            return
        }

        let token = UUID()
        activeToken = token
        defer {
            if activeToken == token {
                isLoading = false
            }
        }

        if cached?.profileID != profileID {
            cached = nil
        }

        let service = container.recommendationService
        let settings = profileManager.settings
        let now = service.currentDate()

        if let disk = await service.loadCachedShelves(profileID: profileID) {
            guard !Task.isCancelled, activeToken == token else { return }
            if cached == nil || disk.generatedAt >= (cached?.generatedAt ?? .distantPast) {
                cached = disk
            }
        }
        guard !Task.isCancelled, activeToken == token else { return }

        let today = StableRandom.dayStamp(for: now)
        let fingerprint = RecommendationFingerprint.make(profileID: profileID, state: state)
        let configurationKey = RecommendationFingerprint.configurationKey(
            tmdbKey: settings.tmdbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
            tmdbBaseURL: container.tmdbClient.baseURL.absoluteString
        )
        if let cached,
           cached.profileID == profileID,
           cached.isEnabled,
           cached.schemaVersion == CachedForYouShelves.currentSchemaVersion,
           cached.dayStamp == today,
           cached.fingerprint == fingerprint,
           cached.configurationKey == configurationKey {
            return
        }

        isLoading = true
        let refreshed = await service.refreshShelves(profileID: profileID, state: state, now: now)
        guard !Task.isCancelled, activeToken == token else { return }
        if let refreshed {
            cached = refreshed
        } else if let cached, cached.profileID == profileID {
            // Keep last-good shelves on a quiet refresh failure.
        } else {
            cached = nil
        }
        isLoading = false
    }

    // MARK: - Actions

    private func toggleLiked(_ title: Title) {
        let identity = TitleIdentity(title: title)
        Task {
            let existing = profileManager.recommendationState.feedback(for: identity)
            if existing?.kind == .liked {
                try? await profileManager.clearRecommendationFeedback(for: identity)
            } else {
                _ = try? await profileManager.setRecommendationFeedback(.liked, for: title)
            }
        }
    }

    private func dismissPicker() {
        Task {
            try? await profileManager.dismissRecommendationPicker()
        }
    }

    private func toggleLibrary(_ title: Title) {
        Task {
            if profileManager.library.contains(where: { $0.title.id == title.id }) {
                try? await profileManager.removeFromLibrary(titleID: title.id)
            } else {
                _ = try? await profileManager.addToLibrary(title)
            }
        }
    }

    private func notInterested(_ title: Title) {
        Task {
            _ = try? await profileManager.setRecommendationFeedback(.dismissed, for: title)
        }
    }

    private func markWatched(_ title: Title) {
        Task {
            _ = try? await profileManager.setRecommendationFeedback(.watched, for: title)
        }
    }
}

// MARK: - Shelf row

private struct ForYouShelfRow: View {
    let shelf: ForYouShelf
    let libraryIDs: Set<String>
    let onSelect: (Title) -> Void
    let onToggleLibrary: (Title) -> Void
    let onMoreLike: (Title) -> Void
    let onNotInterested: (Title) -> Void
    let onMarkWatched: (Title) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(shelf.items) { item in
                        Button {
                            onSelect(item.title)
                        } label: {
                            ForYouTitleCard(
                                item: item,
                                showReason: shelf.kind == .topPicks
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                onToggleLibrary(item.title)
                            } label: {
                                Label(
                                    libraryIDs.contains(item.title.id) ? "Remove from Library" : "Add to Library",
                                    systemImage: libraryIDs.contains(item.title.id) ? "minus.circle" : "plus.circle"
                                )
                            }
                            Button {
                                onMoreLike(item.title)
                            } label: {
                                Label("More Like This", systemImage: "sparkles")
                            }
                            Button {
                                onNotInterested(item.title)
                            } label: {
                                Label("Not Interested", systemImage: "hand.thumbsdown")
                            }
                            Button {
                                onMarkWatched(item.title)
                            } label: {
                                Label("Mark Watched", systemImage: "checkmark.circle")
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct ForYouTitleCard: View {
    let item: RankedTitle
    let showReason: Bool

    private var title: Title { item.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                AsyncPosterImage(path: title.posterPath, size: "w342", cornerRadius: 12)
                if let rating = title.rating, rating > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(String(format: "%.1f", rating))
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            // A fixed size keeps posters equal next to cards with longer text.
            .frame(width: 150, height: 225)

            Text(title.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if showReason {
                Text(item.reasonText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(VesperTheme.accent.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let year = VesperFormat.year(from: title.releaseDate) {
                Text(year)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
            }
        }
        .frame(width: 150, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [title.name]
        if showReason {
            parts.append(item.reasonText)
        } else if let year = VesperFormat.year(from: title.releaseDate) {
            parts.append(year)
        }
        if let rating = title.rating, rating > 0 {
            parts.append(String(format: "%.1f rating", rating))
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Next Up

private struct ForYouNextUpShelf: View {
    let items: [NextUpItem]
    let libraryIDs: Set<String>
    let startingID: String?
    let onPlay: (NextUpItem) -> Void
    let onDetails: (NextUpItem) -> Void
    let onToggleLibrary: (Title) -> Void
    let onMoreLike: (Title) -> Void
    let onNotInterested: (Title) -> Void
    let onMarkWatched: (Title) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Next Up")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text("The next episode after what you finished")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(items) { item in
                        Button {
                            onPlay(item)
                        } label: {
                            card(item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Plays right away. Touch and hold for more options.")
                        .contextMenu {
                            Button {
                                onDetails(item)
                            } label: {
                                Label("Go to Series", systemImage: "info.circle")
                            }
                            Button {
                                onToggleLibrary(item.series)
                            } label: {
                                Label(
                                    libraryIDs.contains(item.series.id) ? "Remove from Library" : "Add to Library",
                                    systemImage: libraryIDs.contains(item.series.id) ? "minus.circle" : "plus.circle"
                                )
                            }
                            Button {
                                onMoreLike(item.series)
                            } label: {
                                Label("More Like This", systemImage: "sparkles")
                            }
                            Button {
                                onNotInterested(item.series)
                            } label: {
                                Label("Not Interested", systemImage: "hand.thumbsdown")
                            }
                            Button {
                                onMarkWatched(item.series)
                            } label: {
                                Label("Mark Watched", systemImage: "checkmark.circle")
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func card(_ item: NextUpItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                AsyncBackdropImage(
                    path: item.stillPath ?? item.series.backdropPath,
                    size: "w780",
                    cornerRadius: 12
                )
                .frame(width: 286)

                LinearGradient(
                    colors: [.clear, .black.opacity(0.82)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        VesperBadge(text: item.episodeTag, tint: VesperTheme.accent, onArtwork: true)
                        Spacer()
                        CardPlayIcon(isStarting: startingID == item.id)
                    }
                    Spacer(minLength: 18)
                    Text("After \(item.lastWatchedLabel)")
                        .font(VesperFont.micro)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(11)
            }
            .frame(width: 286)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )

            Text(item.series.name)
                .font(VesperFont.headline)
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(1)
            Text(item.episodeName)
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 286, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Next Up, \(item.series.name), \(item.episodeTag), \(item.episodeName)")
    }
}

// MARK: - Cold start picker

private struct ColdStartPickerCard: View {
    let suggestions: [Title]
    let likedKeys: Set<String>
    let onToggleLike: (Title) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Pick a few you like")
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Text("Choose a few Titles to tune personalized recommendations for this Profile.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(VesperTheme.textSecondary)
                        .padding(8)
                        .background(Circle().fill(VesperTheme.surfaceElevated))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Pick a few you like")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(suggestions, id: \.self) { title in
                        let liked = likedKeys.contains(TitleIdentity(title: title).key)
                        Button {
                            onToggleLike(title)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    AsyncPosterImage(path: title.posterPath, size: "w342", cornerRadius: 10)
                                    Image(systemName: liked ? "heart.fill" : "heart")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(liked ? VesperTheme.accent : .white)
                                        .padding(6)
                                        .background(Color.black.opacity(0.65), in: Circle())
                                        .padding(6)
                                }
                                Text(title.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(VesperTheme.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(width: 112, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(liked ? "Liked \(title.name), tap to remove" : "Like \(title.name)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }
}

// MARK: - Skeleton placeholders

private struct ForYouSkeletonView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 14) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(VesperTheme.surfaceElevated)
                        .frame(width: 190, height: 20)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(0..<5, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(VesperTheme.surfaceElevated)
                                        .frame(width: 150, height: 225)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(VesperTheme.surfaceElevated)
                                        .frame(width: 112, height: 12)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(VesperTheme.surface.opacity(0.7))
                                        .frame(width: 68, height: 10)
                                }
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading personalized recommendations")
    }
}

// MARK: - More Like This sheet

struct MoreLikeThisSheet: View {
    let title: Title

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var results: [RankedTitle] = []
    @State private var isLoading = true

    private var profileManager: ProfileManager { container.profileManager }

    private var taskKey: String {
        "\(TitleIdentity(title: title).key)|\(profileManager.activeProfileID?.uuidString ?? "none")"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Similar to \(title.name)")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)

                    if isLoading {
                        VStack(spacing: 12) {
                            ProgressView().tint(VesperTheme.accent)
                            Text("Finding similar Titles…")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else if results.isEmpty {
                        VesperEmptyState(
                            systemImage: "sparkles",
                            title: "No similar Titles found",
                            message: "Try again when TMDB or Cinemeta is reachable."
                        )
                        .padding(.top, 24)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)],
                            alignment: .leading,
                            spacing: 20
                        ) {
                            ForEach(results) { item in
                                Button {
                                    dismiss()
                                    router.push(item.title)
                                } label: {
                                    TitlePosterCard(title: item.title)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(24)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle("More Like This")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: taskKey) {
                await load()
            }
        }
        .preferredColorScheme(.dark)
    }

    private func load() async {
        isLoading = true
        guard let profileID = profileManager.activeProfileID else {
            results = []
            isLoading = false
            return
        }
        let state = profileManager.activeProfileState
        let loaded = await container.recommendationService.moreLikeThis(
            for: title,
            profileID: profileID,
            profileState: state,
            now: Date()
        )
        guard !Task.isCancelled else { return }
        results = loaded
        isLoading = false
    }
}
