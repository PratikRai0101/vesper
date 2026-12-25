import SwiftUI

// MARK: - Poster card

/// Poster card from the Library board: 2:3 artwork, progress line or a black
/// watched tick, 15 pt semibold title and the one-line watch state below.
struct LibraryPosterCard: View {
    let summary: LibraryItemSummary

    private var title: Title { summary.item.title }
    private var statusLabel: String { LibraryCardLabel.text(for: summary) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                VesperArtworkView(
                    url: TMDBImageURL.poster(title.posterPath, size: "w500"),
                    cornerRadius: VesperRadius.poster,
                    placeholderIcon: "film"
                )
                .aspectRatio(VesperTheme.posterAspectRatio, contentMode: .fit)

                if summary.status == .watching, let progress = summary.progressFraction {
                    VesperProgressBar(value: progress, height: VesperLayout.progressHeight)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            }
            .overlay(alignment: .topTrailing) {
                if summary.status == .watched {
                    ZStack {
                        Circle().fill(Color.black)
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 28, height: 28)
                    .padding(10)
                }
            }

            Text(title.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(1)
                .padding(.top, 10)

            Text(statusLabel)
                .font(.system(size: 14))
                .foregroundStyle(VesperTheme.onDarkSecondary)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title.name), \(statusLabel)")
    }
}

// MARK: - Three you saved for later

enum LibraryThreeCopy {
    static func item(_ pick: LibraryThreePick) -> VesperWideCardItem {
        let title = pick.title
        return VesperWideCardItem(
            id: pick.identityKey,
            imageURL: TMDBImageURL.backdrop(title.backdropPath, size: "w780")
                ?? TMDBImageURL.poster(title.posterPath, size: "w500"),
            eyebrow: pick.eyebrow,
            title: title.name,
            subtitle: pick.subtitle,
            accessibilityLabel: "\(pick.eyebrow), \(title.name), \(pick.subtitle)"
        )
    }
}

// MARK: - Empty Library

struct LibraryEmptyState: View {
    let layout: VesperLayoutClass
    let startPicks: [RankedTitle]
    let onSelect: (Title) -> Void

    private var topPadding: CGFloat {
        switch layout {
        case .landscape: return 150
        case .portrait: return 160
        case .compact: return 116
        }
    }

    private var sectionGap: CGFloat {
        switch layout {
        case .landscape: return 180
        case .portrait: return 130
        case .compact: return 64
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nothing saved yet")
                .font(.system(size: layout == .compact ? 38 : 44, weight: .heavy))
                .tracking(-1.32)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Tap + on anything you want to come back to, and it waits here.")
                .font(.system(size: 18))
                .lineSpacing(5)
                .foregroundStyle(Color.white.opacity(0.80))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
                .frame(maxWidth: layout == .compact ? .infinity : 640, alignment: .leading)

            if !startPicks.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    VesperSectionHeading(title: "Three to start with")
                    VesperWideCardRow(
                        items: startPicks.map { SearchCopy.wideItem($0) },
                        layout: layout,
                        imageAspectRatio: 16.0 / 9.0
                    ) { item in
                        if let ranked = startPicks.first(where: { $0.identity.key == item.id }) {
                            onSelect(ranked.title)
                        }
                    }
                }
                .padding(.top, sectionGap)
            }
        }
        .padding(.top, topPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Library cards") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .top, spacing: 16) {
                VesperWideCardRow(
                    items: [
                        VesperWideCardItem(
                            id: "1",
                            imageURL: nil,
                            eyebrow: "Saved the longest",
                            title: "Elephants Dream",
                            subtitle: "11 min"
                        ),
                        VesperWideCardItem(
                            id: "2",
                            imageURL: nil,
                            eyebrow: "Most like what you finish",
                            title: "Cosmos Laundromat",
                            subtitle: "12 min"
                        ),
                        VesperWideCardItem(
                            id: "3",
                            imageURL: nil,
                            eyebrow: "The shortest",
                            title: "Spright Fright",
                            subtitle: "8 min"
                        )
                    ],
                    layout: .landscape,
                    imageAspectRatio: 352.0 / 180.0,
                    onSelect: { _ in }
                )
            }
        }
        .padding(48)
    }
    .frame(width: 1194, height: 340)
}
