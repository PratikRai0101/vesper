import SwiftUI

extension View {
    /// Shows the player over the whole app while something plays.
    func presentsPlayer(router: AppRouter) -> some View {
        modifier(PlayerPresentation(router: router))
    }
}

private struct PlayerPresentation: ViewModifier {
    @Environment(AppContainer.self) private var container
    let router: AppRouter

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(
            get: { container.activePlayerController != nil },
            set: { if !$0 { close() } }
        )) {
            if let controller = container.activePlayerController {
                VesperPlayerView(controller: controller, actions: actions(for: controller))
                    .id(ObjectIdentifier(controller))
                    .statusBarHidden(true)
                    .persistentSystemOverlays(.hidden)
            }
        }
    }

    private func close() {
        Task { await container.dismissActivePlayer() }
    }

    private func actions(for controller: PlayerController) -> PlayerActions {
        PlayerActions(
            close: close,
            playNextEpisode: { await container.playNextEpisode(from: controller) },
            openTitle: { title in
                Task {
                    await container.dismissActivePlayer()
                    if router.currentTitleRoute?.id != title.id { router.push(title) }
                }
            },
            openVideo: { video in
                Task {
                    await container.dismissActivePlayer()
                    router.path.append(.pickPlayer(video))
                }
            },
            oneMore: { await container.oneMoreItems(after: controller, tonight: router.tonight) },
            isLoved: { container.isLoved(controller.title) },
            toggleLove: { container.toggleLove(controller.title) }
        )
    }
}

extension AppContainer {
    func isLoved(_ title: Title) -> Bool {
        profileManager.activeProfileState.recommendations
            .feedback(for: TitleIdentity(title: title))?.kind == .liked
    }

    func toggleLove(_ title: Title) {
        let isLoved = isLoved(title)
        Task {
            if isLoved {
                try? await profileManager.clearRecommendationFeedback(for: TitleIdentity(title: title))
            } else {
                _ = try? await profileManager.setRecommendationFeedback(.liked, for: title)
            }
        }
    }

    /// The cards for the end page, looked up during the last minute.
    func oneMoreItems(
        after controller: PlayerController,
        tonight: TonightThreeSession
    ) async -> [OneMoreItem] {
        let state = profileManager.activeProfileState
        let similar = await recommendationService.moreLikeThis(
            for: controller.title,
            profileID: profileManager.activeProfileID ?? UUID(),
            profileState: state,
            now: Date()
        ).map(\.title)
        var watched = Set(state.recommendations.feedback
            .filter { $0.kind == .disliked }.map(\.identity.key))
        for title in state.watchedTitles { watched.insert(TitleIdentity(title: title).key) }
        let picks = (tonight.deck?.current ?? []) + (tonight.deck?.remaining ?? [])
        return OneMorePlanner.plan(
            finished: controller.title,
            nextEpisode: controller.nextEpisode,
            similar: similar,
            tonight: picks,
            video: profileManager.picks.notSeenYet,
            watchedKeys: watched
        )
    }
}
