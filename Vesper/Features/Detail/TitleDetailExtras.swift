import SwiftUI

// MARK: - Feedback buttons

/// "Love it" / "Not for me" feedback buttons shown next to the Library button.
/// Tapping the selected option again clears the feedback.
struct TitleDetailFeedbackButtons: View {
    let title: Title

    @Environment(AppContainer.self) private var container
    @State private var isBusy = false

    private var profileManager: ProfileManager { container.profileManager }
    private var identity: TitleIdentity { TitleIdentity(title: title) }

    private var current: RecommendationFeedbackKind? {
        profileManager.recommendationState.feedback(for: identity)?.kind
    }

    var body: some View {
        HStack(spacing: 8) {
            feedbackButton(
                kind: .liked,
                label: "Love it",
                icon: current == .liked ? "heart.fill" : "heart",
                activeTint: VesperTheme.accent
            )
            feedbackButton(
                kind: .disliked,
                label: "Not for me",
                icon: current == .disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                activeTint: VesperTheme.danger
            )
        }
    }

    private func feedbackButton(
        kind: RecommendationFeedbackKind,
        label: String,
        icon: String,
        activeTint: Color
    ) -> some View {
        let isSelected = current == kind
        return Button {
            toggle(kind)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(label)
            }
        }
        .buttonStyle(
            VesperSecondaryButtonStyle(
                tint: isSelected ? activeTint : VesperTheme.textPrimary
            )
        )
        .disabled(isBusy)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func toggle(_ kind: RecommendationFeedbackKind) {
        guard !isBusy else { return }
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            if current == kind {
                try? await profileManager.clearRecommendationFeedback(for: identity)
            } else {
                _ = try? await profileManager.setRecommendationFeedback(kind, for: title)
            }
        }
    }
}

// MARK: - More Like This shelf

/// Inline "More Like This" shelf for Title detail. Loads from the same
/// TMDB/Cinemeta candidate pipeline as Home and hides itself when empty.
struct TitleDetailMoreLikeThisSection: View {
    let title: Title

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @State private var results: [Title] = []
    @State private var isLoading = true

    private var profileManager: ProfileManager { container.profileManager }

    private var taskKey: String {
        "\(TitleIdentity(title: title).key)|\(profileManager.activeProfileID?.uuidString ?? "none")"
    }

    var body: some View {
        if isLoading || !results.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("More Like This")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)

                if isLoading {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(0..<5, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(VesperTheme.surfaceElevated)
                                    .frame(width: 150, height: 225)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityHidden(true)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(results, id: \.self) { item in
                                Button {
                                    router.push(item)
                                } label: {
                                    TitlePosterCard(title: item, width: 150)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .task(id: taskKey) {
                await load()
            }
        }
    }

    private func load() async {
        guard let profileID = profileManager.activeProfileID else {
            results = []
            isLoading = false
            return
        }
        isLoading = true
        let state = profileManager.activeProfileState
        let ranked = await container.recommendationService.moreLikeThis(
            for: title,
            profileID: profileID,
            profileState: state,
            now: Date()
        )
        guard !Task.isCancelled else { return }
        results = ranked.map(\.title)
        isLoading = false
    }
}
