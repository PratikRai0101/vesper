import SwiftUI

/// Landscape-card shelf for Blender Studio: Home's "Free from Blender Studio"
/// and the "More from Blender Studio" shelf on film and series pages.
struct StudioLandscapeShelf: View {
    let title: String
    let items: [BlenderStudioShelfItem]
    let layout: VesperLayoutClass
    var showsArrow: Bool = true
    /// True when the caller already applies the page's horizontal margin.
    var isInset: Bool = false
    var onHeadingTap: (() -> Void)? = nil
    let onSelect: (BlenderStudioShelfItem) -> Void

    private var margin: CGFloat { layout.horizontalMargin }
    private var cardWidth: CGFloat {
        layout == .compact ? 244 : 282
    }
    private var cardHeight: CGFloat {
        (cardWidth * 158 / 282).rounded()
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                heading
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(items) { item in
                            card(item)
                        }
                    }
                    .padding(.leading, isInset ? 0 : margin)
                    .padding(.trailing, isInset ? 0 : margin)
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
            }
        }
    }

    @ViewBuilder
    private var heading: some View {
        let heading = VesperSectionHeading(
            title: title,
            showsArrow: showsArrow,
            action: onHeadingTap
        )
        if isInset {
            heading
        } else {
            heading.padding(.leading, margin)
        }
    }

    private func card(_ item: BlenderStudioShelfItem) -> some View {
        Button {
            onSelect(item)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VesperArtworkView(
                    url: item.imageURL,
                    cornerRadius: 14,
                    placeholderIcon: "photo"
                )
                .frame(width: cardWidth, height: cardHeight)

                Text(item.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)

                Text(item.subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .padding(.top, 3)
            }
            .frame(width: cardWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(item.subtitle)")
    }
}

