import SwiftUI

/// Poster rail for Home's personal and fallback discovery shelves. Cards are
/// captionless like the Main board's "Because you liked …" shelf.
struct HomePosterRail: View {
    let title: String
    let items: [VesperPosterItem]
    let layout: VesperLayoutClass
    var showsArrow: Bool = false
    var onHeadingTap: (() -> Void)? = nil
    let onSelect: (VesperPosterItem) -> Void

    private var posterWidth: CGFloat {
        switch layout {
        case .landscape: return 204
        case .portrait: return 176
        case .compact: return 148
        }
    }

    private var spacing: CGFloat {
        switch layout {
        case .landscape: return 19
        case .portrait: return 16
        case .compact: return 14
        }
    }

    var body: some View {
        VesperPosterShelf(
            title: title,
            items: items,
            posterWidth: posterWidth,
            spacing: spacing,
            showsCaption: false,
            showsArrow: showsArrow,
            onHeadingTap: onHeadingTap,
            onSelect: onSelect
        )
    }
}

/// Offline variant of Continue Watching: titles that need the internet, dimmed
/// and desaturated under "Waiting for internet".
struct HomeOfflineWaitingRow: View {
    let entries: [ContinueWatchingEntry]
    let cardWidth: CGFloat

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Waiting for internet")

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(entries) { entry in
                            VesperLandscapeCard(
                                imageURL: entry.imageURL,
                                title: entry.title.name,
                                width: cardWidth,
                                titleSize: 16,
                                titleWeight: .semibold
                            )
                            .saturation(0)
                            .opacity(0.5)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(entry.title.name), waiting for internet")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview("Home rails") {
    let title = Title(tmdbID: 1, name: "Coffee Run", kind: .movie)
    let progress = WatchProgress(
        profileID: UUID(),
        target: .title(titleID: title.id),
        positionSeconds: 127,
        durationSeconds: 180
    )
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 28) {
            HomePosterRail(
                title: "Because you liked Sprite Fright",
                items: [
                    VesperPosterItem(id: "1", imageURL: nil, title: "Cosmos Laundromat"),
                    VesperPosterItem(id: "2", imageURL: nil, title: "Elephants Dream"),
                    VesperPosterItem(id: "3", imageURL: nil, title: "Charge")
                ],
                layout: .landscape,
                onSelect: { _ in }
            )
            HomeOfflineWaitingRow(
                entries: [
                    ContinueWatchingEntry(progress: progress, title: title, episodeTag: nil)
                ],
                cardWidth: 256
            )
        }
        .padding(36)
    }
}
