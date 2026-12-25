import SwiftUI

/// Horizontal scrolling shelf with the board's section heading. Content is a
/// LazyHStack of fixed-width cards (posters or landscape cards).
struct VesperShelf<Content: View>: View {
    let title: String
    var showsArrow: Bool = false
    var onHeadingTap: (() -> Void)? = nil
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: showsArrow ? 4 : 14) {
            VesperSectionHeading(
                title: title,
                showsArrow: showsArrow,
                action: onHeadingTap
            )
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    content
                }
                .padding(.vertical, 2)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Poster rail used by Home's personal shelves.
struct VesperPosterShelf: View {
    let title: String
    let items: [VesperPosterItem]
    var posterWidth: CGFloat = 204
    var spacing: CGFloat = 19
    var showsCaption: Bool = false
    var showsArrow: Bool = false
    var onHeadingTap: (() -> Void)? = nil
    let onSelect: (VesperPosterItem) -> Void

    var body: some View {
        if !items.isEmpty {
            VesperShelf(
                title: title,
                showsArrow: showsArrow,
                onHeadingTap: onHeadingTap,
                spacing: spacing
            ) {
                ForEach(items) { item in
                    Button {
                        onSelect(item)
                    } label: {
                        VesperPosterCard(
                            imageURL: item.imageURL,
                            title: item.title,
                            subtitle: item.subtitle,
                            width: posterWidth,
                            progress: item.progress,
                            isWatched: item.isWatched,
                            showsCaption: showsCaption
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct VesperPosterItem: Identifiable, Hashable {
    let id: String
    let imageURL: URL?
    let title: String
    var subtitle: String? = nil
    var progress: Double? = nil
    var isWatched: Bool = false

    init(
        id: String,
        imageURL: URL?,
        title: String,
        subtitle: String? = nil,
        progress: Double? = nil,
        isWatched: Bool = false
    ) {
        self.id = id
        self.imageURL = imageURL
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.isWatched = isWatched
    }
}

#Preview("Shelves") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 28) {
            VesperShelf(title: "Continue Watching", spacing: 16) {
                ForEach(0..<4, id: \.self) { index in
                    VesperLandscapeCard(
                        imageURL: nil,
                        title: "Title \(index + 1)",
                        subtitle: "\(index + 1) min left",
                        progress: 0.4,
                        width: 256
                    )
                }
            }
            VesperPosterShelf(
                title: "Because you liked Sprite Fright",
                items: [
                    VesperPosterItem(id: "a", imageURL: nil, title: "Cosmos Laundromat"),
                    VesperPosterItem(id: "b", imageURL: nil, title: "Elephants Dream"),
                    VesperPosterItem(id: "c", imageURL: nil, title: "Charge")
                ],
                posterWidth: 160,
                spacing: 18,
                onSelect: { _ in }
            )
        }
        .padding(32)
    }
}
