import SwiftUI

/// Card used by the three-card rows on Search, Library and Downloads:
/// artwork, optional progress bar over the still, a small eyebrow, a bold
/// title and a quiet sub line.
struct VesperWideCardItem: Identifiable, Hashable {
    let id: String
    let imageURL: URL?
    let eyebrow: String
    let title: String
    let subtitle: String?
    var progress: Double? = nil
    var accessibilityLabel: String? = nil

    init(
        id: String,
        imageURL: URL?,
        eyebrow: String,
        title: String,
        subtitle: String? = nil,
        progress: Double? = nil,
        accessibilityLabel: String? = nil
    ) {
        self.id = id
        self.imageURL = imageURL
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.accessibilityLabel = accessibilityLabel
    }
}

struct VesperWideCard: View {
    let item: VesperWideCardItem
    /// Width divided by height of the still.
    var imageAspectRatio: CGFloat = 16.0 / 9.0
    var cornerRadius: CGFloat = VesperRadius.card

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                VesperArtworkView(
                    url: item.imageURL,
                    cornerRadius: cornerRadius,
                    placeholderIcon: "photo"
                )
                .aspectRatio(imageAspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)

                if let progress = item.progress {
                    VesperProgressBar(value: progress, height: VesperLayout.progressHeight)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }

            Text(item.eyebrow)
                .font(VesperFont.cardLabel)
                .foregroundStyle(VesperTheme.textSecondary)
                .lineLimit(1)
                .padding(.top, 12)

            Text(item.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)

            if let subtitle = item.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(VesperFont.cardSub)
                    .foregroundStyle(VesperTheme.onDarkSecondary)
                    .lineLimit(1)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Three equal wide cards: side by side in landscape and portrait, stacked
/// one per line in compact width.
struct VesperWideCardRow: View {
    let items: [VesperWideCardItem]
    let layout: VesperLayoutClass
    var imageAspectRatio: CGFloat = 16.0 / 9.0
    let onSelect: (VesperWideCardItem) -> Void

    var body: some View {
        if layout == .compact {
            VStack(alignment: .leading, spacing: 18) {
                cards
            }
        } else {
            HStack(alignment: .top, spacing: layout == .landscape ? 21 : 17) {
                cards
                // One or two cards keep a third of the width each.
                ForEach(0..<max(0, 3 - items.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        }
    }

    @ViewBuilder
    private var cards: some View {
        ForEach(items) { item in
            Button {
                onSelect(item)
            } label: {
                VesperWideCard(item: item, imageAspectRatio: imageAspectRatio)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(item.accessibilityLabel ?? Self.label(for: item))
        }
    }

    static func label(for item: VesperWideCardItem) -> String {
        [item.eyebrow, item.title, item.subtitle ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

#Preview("Wide cards") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 24) {
            VesperWideCardRow(
                items: [
                    VesperWideCardItem(
                        id: "1",
                        imageURL: nil,
                        eyebrow: "Finish it",
                        title: "Spring",
                        subtitle: "5 min left",
                        progress: 0.36
                    ),
                    VesperWideCardItem(
                        id: "2",
                        imageURL: nil,
                        eyebrow: "Next episode",
                        title: "Caminandes 3: Llamigos",
                        subtitle: "2 min"
                    ),
                    VesperWideCardItem(
                        id: "3",
                        imageURL: nil,
                        eyebrow: "Not started",
                        title: "Elephants Dream",
                        subtitle: "11 min"
                    )
                ],
                layout: .landscape,
                imageAspectRatio: 352.0 / 180.0,
                onSelect: { _ in }
            )
        }
        .padding(48)
    }
    .frame(width: 1194, height: 400)
}
