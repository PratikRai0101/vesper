import SwiftUI

extension TitleDetailView {

    // MARK: - More lists

    func loadMoreLike() async {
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

    func loadMoreFrom(_ target: MoreFromTarget?) async {
        moreFromItems = []
        guard let target else { return }
        let listLoader = container.makeMoreListLoader(for: target.source)
        await listLoader.loadFirstIfNeeded()
        guard !Task.isCancelled else { return }
        moreFromItems = listLoader.items.filter { $0.id != currentTitle.id }
    }
}
