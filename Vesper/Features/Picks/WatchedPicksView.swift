import SwiftUI

/// Every video that was played, by day, and the ones the viewer loves.
struct WatchedPicksView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var showsLoved = false

    private var picks: PicksModel { container.picks }

    var body: some View {
        VesperPage(onBack: { router.goBack() }, topInset: 104) { layout, _ in
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Your videos")
                        .font(VesperFont.pageTitle)
                        .tracking(-1.3)
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        VesperFilterChip(title: "Watched", isSelected: !showsLoved) { showsLoved = false }
                        VesperFilterChip(title: "Loved", isSelected: showsLoved) { showsLoved = true }
                    }
                }
                if showsLoved { loved(layout) } else { watched(layout) }
            }
            .padding(.horizontal, layout.horizontalMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func watched(_ layout: VesperLayoutClass) -> some View {
        let days = picks.state.watchedByDay(now: Date())
        if days.isEmpty { nothing("Videos you play in Picks are kept here.") }
        LazyVStack(alignment: .leading, spacing: 36) {
            ForEach(days, id: \.videos.first?.id) { day in
                VStack(alignment: .leading, spacing: 14) {
                    VesperSectionHeading(title: day.day)
                        .accessibilityAddTraits(.isHeader)
                    grid(day.videos, layout)
                }
            }
        }
    }

    @ViewBuilder
    private func loved(_ layout: VesperLayoutClass) -> some View {
        if picks.state.loved.isEmpty { nothing("Tap the heart on a video and it is kept here.") }
        grid(picks.state.loved.map(\.video), layout)
    }

    private func grid(_ videos: [PickVideo], _ layout: VesperLayoutClass) -> some View {
        let count = layout == .landscape ? 4 : layout == .portrait ? 3 : 2
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 19, alignment: .top), count: count),
            alignment: .leading, spacing: 28
        ) {
            ForEach(videos) { PickCard(video: $0, removesFromWatched: !showsLoved) }
        }
    }

    private func nothing(_ text: String) -> some View {
        Text(text)
            .font(VesperFont.messageBody)
            .foregroundStyle(Color.white.opacity(0.86))
    }
}
