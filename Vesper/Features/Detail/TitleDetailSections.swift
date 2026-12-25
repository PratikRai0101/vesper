import SwiftUI

/// "More like this": a full horizontal shelf of posters with an arrow to the
/// complete list. Captionless like the boards.
struct TitleMoreLikeShelfView: View {
    let items: [Title]
    let isLoading: Bool
    let layout: VesperLayoutClass
    let onOpenTitle: (Title) -> Void
    let onOpenAll: () -> Void

    private var margin: CGFloat { layout.horizontalMargin }
    private var posterWidth: CGFloat {
        switch layout {
        case .landscape: return 160
        case .portrait: return 168
        case .compact: return 144
        }
    }
    private var posterHeight: CGFloat { posterWidth / VesperTheme.posterAspectRatio }

    var body: some View {
        if isLoading || !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                VesperSectionHeading(
                    title: "More like this",
                    showsArrow: true,
                    action: onOpenAll
                )
                .padding(.leading, margin)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        if isLoading {
                            ForEach(0..<5, id: \.self) { _ in
                                VesperLoadingPlaceholder(
                                    width: posterWidth,
                                    height: posterHeight,
                                    cornerRadius: 12
                                )
                            }
                        } else {
                            ForEach(items) { item in
                                posterButton(item)
                            }
                        }
                    }
                    .padding(.leading, margin)
                    .padding(.trailing, margin)
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func posterButton(_ item: Title) -> some View {
        Button {
            onOpenTitle(item)
        } label: {
            VesperArtworkView(
                url: TMDBImageURL.poster(item.posterPath, size: "w500"),
                cornerRadius: 12
            )
            .frame(width: posterWidth, height: posterHeight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
    }
}

/// "More from …": landscape cards for the collection, production company or
/// director. Only shown when there is real data.
struct TitleMoreFromShelfView: View {
    let name: String
    let items: [Title]
    let layout: VesperLayoutClass
    let onOpenTitle: (Title) -> Void
    let onOpenAll: () -> Void

    private var margin: CGFloat { layout.horizontalMargin }
    private var cardWidth: CGFloat {
        layout == .compact ? 244 : 282
    }
    private var cardHeight: CGFloat {
        cardWidth * 158 / 282
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                VesperSectionHeading(
                    title: "More from \(name)",
                    showsArrow: true,
                    action: onOpenAll
                )
                .padding(.leading, margin)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(items) { item in
                            card(item)
                        }
                    }
                    .padding(.leading, margin)
                    .padding(.trailing, margin)
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func card(_ item: Title) -> some View {
        let subtitle = TitleDetailCopy.shelfSubtitle(for: item)
        return Button {
            onOpenTitle(item)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VesperArtworkView(
                    url: TMDBImageURL.backdrop(item.backdropPath, size: "w780")
                        ?? TMDBImageURL.poster(item.posterPath, size: "w500"),
                    cornerRadius: 14,
                    placeholderIcon: "photo"
                )
                .frame(width: cardWidth, height: cardHeight)

                Text(item.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .padding(.top, 3)
                }
            }
            .frame(width: cardWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(subtitle.isEmpty ? item.name : "\(item.name), \(subtitle)")
    }
}

/// "Who made it" and "Good to know": two columns of rows, only real data.
struct TitleFactsColumnsView: View {
    let whoRows: [TitleFactRow]
    let goodRows: [TitleFactRow]
    let layout: VesperLayoutClass

    private var margin: CGFloat { layout.horizontalMargin }
    private var labelWidth: CGFloat {
        switch layout {
        case .landscape: return 150
        case .portrait: return 100
        case .compact: return 110
        }
    }

    var body: some View {
        Group {
            if layout == .compact {
                VStack(alignment: .leading, spacing: 30) {
                    if !whoRows.isEmpty {
                        column(title: "Who made it", rows: whoRows)
                    }
                    if !goodRows.isEmpty {
                        column(title: "Good to know", rows: goodRows)
                    }
                }
            } else if !whoRows.isEmpty && !goodRows.isEmpty {
                HStack(alignment: .top, spacing: layout == .portrait ? 24 : 22) {
                    column(title: "Who made it", rows: whoRows)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    column(title: "Good to know", rows: goodRows)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if !whoRows.isEmpty {
                column(title: "Who made it", rows: whoRows)
                    .frame(maxWidth: layout == .portrait ? 365 : 538, alignment: .leading)
            } else if !goodRows.isEmpty {
                column(title: "Good to know", rows: goodRows)
                    .frame(maxWidth: layout == .portrait ? 365 : 538, alignment: .leading)
            }
        }
        .padding(.horizontal, margin)
    }

    private func column(title: String, rows: [TitleFactRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.22)
                .foregroundStyle(.white)
                .padding(.bottom, 14)
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 20) {
                    Text(row.label)
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(width: labelWidth, alignment: .leading)
                    Text(row.value)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 16))
                .padding(.vertical, 14)
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(row.label): \(row.value)")
            }
        }
    }
}
