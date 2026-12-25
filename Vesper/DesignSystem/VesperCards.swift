import SwiftUI

// MARK: - Shared artwork

/// Poster/backdrop artwork backed by the two-tier image cache with the
/// board's subtle placeholder while loading.
struct VesperArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = VesperRadius.poster
    var placeholderIcon: String = "film"

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, VesperTheme.panel],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: placeholderIcon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(VesperTheme.textTertiary)
            VesperCachedImage(url: url) {
                Color.clear
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Poster card

/// Poster card from the Library, Search and shelf boards: artwork, optional
/// progress bar over the poster, watched tick, title and a sub line.
struct VesperPosterCard: View {
    let imageURL: URL?
    let title: String
    var subtitle: String? = nil
    var width: CGFloat? = nil
    var progress: Double? = nil
    var isWatched: Bool = false
    var showsCaption: Bool = true

    init(
        imageURL: URL?,
        title: String,
        subtitle: String? = nil,
        width: CGFloat? = nil,
        progress: Double? = nil,
        isWatched: Bool = false,
        showsCaption: Bool = true
    ) {
        self.imageURL = imageURL
        self.title = title
        self.subtitle = subtitle
        self.width = width
        self.progress = progress
        self.isWatched = isWatched
        self.showsCaption = showsCaption
    }

    init(
        title: Title,
        subtitle: String? = nil,
        width: CGFloat? = nil,
        progress: Double? = nil,
        isWatched: Bool = false,
        showsCaption: Bool = true
    ) {
        self.init(
            imageURL: TMDBImageURL.poster(title.posterPath, size: "w500"),
            title: title.name,
            subtitle: subtitle,
            width: width,
            progress: progress,
            isWatched: isWatched,
            showsCaption: showsCaption
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottom) {
                if let width {
                    VesperArtworkView(url: imageURL, cornerRadius: VesperRadius.poster)
                        .frame(
                            width: width,
                            height: width / VesperTheme.posterAspectRatio
                        )
                } else {
                    VesperArtworkView(url: imageURL, cornerRadius: VesperRadius.poster)
                        .aspectRatio(VesperTheme.posterAspectRatio, contentMode: .fit)
                }

                if let progress {
                    VesperProgressBar(value: progress, height: VesperLayout.progressHeight)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isWatched {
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

            if showsCaption {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(VesperFont.captionSmall)
                            .foregroundStyle(VesperTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [title]
        if let subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let progress { parts.append("\(Int((progress * 100).rounded())) percent watched") }
        if isWatched { parts.append("Watched") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Landscape card

/// 16:9 landscape card from the Home, Downloads and film boards.
///
/// - `eyebrow` sits above the title ("Finish it", "Next episode").
/// - `subtitle` sits below the title ("1 min left", "Comedy · 3 min").
/// - `progress` draws the board's 4 pt bar inset 12 pt at the bottom of the still.
/// - `isSelected` draws the 3 pt white ring around the still.
struct VesperLandscapeCard: View {
    let imageURL: URL?
    let title: String
    var eyebrow: String? = nil
    var subtitle: String? = nil
    var progress: Double? = nil
    var width: CGFloat? = nil
    var titleSize: CGFloat = 16
    var titleWeight: Font.Weight = .semibold
    /// Cards of a set width usually sit in scrolling rows that take their height
    /// from the first card, so their titles get one line unless told otherwise.
    var titleLines: Int? = nil
    var isSelected: Bool = false
    var cornerRadius: CGFloat = VesperRadius.card
    var artworkAspectRatio: CGFloat = VesperTheme.backdropAspectRatio

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                VesperArtworkView(url: imageURL, cornerRadius: cornerRadius, placeholderIcon: "photo")
                    .aspectRatio(artworkAspectRatio, contentMode: .fit)
                    .frame(width: width, height: width.map { $0 / artworkAspectRatio })
                if let progress {
                    VesperProgressBar(value: progress, height: VesperLayout.progressHeight)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 3)
                }
            }

            if let eyebrow, !eyebrow.isEmpty {
                Text(eyebrow)
                    .font(VesperFont.cardLabel)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .padding(.top, 12)
                    .lineLimit(1)
            }

            Text(title)
                .font(.system(size: titleSize, weight: titleWeight))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(titleLines ?? (width == nil ? 2 : 1))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, eyebrow == nil || eyebrow?.isEmpty == true ? 10 : 3)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(VesperFont.cardSub)
                    .foregroundStyle(VesperTheme.onDarkSecondary)
                    .padding(.top, 3)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if let eyebrow, !eyebrow.isEmpty { parts.append(eyebrow) }
        parts.append(title)
        if let subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let progress { parts.append("\(Int((progress * 100).rounded())) percent watched") }
        if isSelected { parts.append("Selected") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Three row

/// Headings such as "Three for tonight" say how many cards there really are.
enum VesperThree {
    static func heading(_ text: String, count: Int) -> String {
        guard text.hasPrefix("Three"), let word = [1: "One", 2: "Two"][count] else { return text }
        return word + text.dropFirst("Three".count)
    }
}

struct VesperThreeItem: Identifiable, Hashable {
    let id: String
    let imageURL: URL?
    let eyebrow: String
    let title: String
    var progress: Double? = nil
    var isSelected: Bool = false
    var accessibilityLabel: String? = nil

    init(
        id: String,
        imageURL: URL?,
        eyebrow: String,
        title: String,
        progress: Double? = nil,
        isSelected: Bool = false,
        accessibilityLabel: String? = nil
    ) {
        self.id = id
        self.imageURL = imageURL
        self.eyebrow = eyebrow
        self.title = title
        self.progress = progress
        self.isSelected = isSelected
        self.accessibilityLabel = accessibilityLabel
    }
}

/// The "Three for tonight" row: three equal cards, one selected with a white
/// ring, and an optional "Show three others" tap target.
struct VesperThreeRow: View {
    var title: String = "Three for tonight"
    let items: [VesperThreeItem]
    var layout: VesperLayoutClass = .landscape
    var showsOthersButton: Bool = true
    var showsEmptyTitleOnly: Bool = false
    /// The wide, low cards of the landscape boards trim film stills a little.
    /// Video thumbnails carry text up to their edges and are shown whole.
    var showsWholePicture: Bool = false
    let onSelect: (VesperThreeItem) -> Void
    var onShowOthers: (() -> Void)? = nil

    private var gap: CGFloat {
        switch layout {
        case .landscape: return 21
        case .portrait: return 17
        case .compact: return 16
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                VesperSectionHeading(title: VesperThree.heading(title, count: items.count))
                Spacer(minLength: 8)
            }
            .overlay(alignment: .trailing) {
                if showsOthersButton, let onShowOthers {
                    VesperQuietButton(title: "Show three others", action: onShowOthers)
                        .offset(y: -1)
                }
            }

            if !showsEmptyTitleOnly && !items.isEmpty {
                if layout == .compact {
                    VStack(spacing: 18) {
                        cards
                    }
                } else {
                    HStack(alignment: .top, spacing: gap) {
                        cards
                        // One or two cards keep a third of the width each.
                        ForEach(0..<max(0, 3 - items.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var cards: some View {
        ForEach(items) { item in
            Button {
                onSelect(item)
            } label: {
                VesperLandscapeCard(
                    imageURL: item.imageURL,
                    title: item.title,
                    eyebrow: item.eyebrow,
                    progress: item.progress,
                    width: nil,
                    titleSize: 17,
                    titleWeight: .bold,
                    isSelected: item.isSelected,
                    artworkAspectRatio: layout == .landscape && !showsWholePicture
                        ? 352.0 / 152.0
                        : VesperTheme.backdropAspectRatio
                )
                .overlay(alignment: .topLeading) {
                    if let label = item.accessibilityLabel {
                        Color.clear.accessibilityLabel(label)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.accessibilityLabel ?? "\(item.eyebrow), \(item.title)")
            .accessibilityAddTraits(item.isSelected ? .isSelected : [])
            .frame(maxWidth: .infinity)
        }
    }
}

#Preview("Cards and three row") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 28) {
            VesperThreeRow(
                items: [
                    VesperThreeItem(
                        id: "spring",
                        imageURL: nil,
                        eyebrow: "Finish it",
                        title: "Spring",
                        progress: 0.36,
                        isSelected: true
                    ),
                    VesperThreeItem(
                        id: "caminandes",
                        imageURL: nil,
                        eyebrow: "Next episode",
                        title: "Caminandes"
                    ),
                    VesperThreeItem(
                        id: "cosmos",
                        imageURL: nil,
                        eyebrow: "New to you",
                        title: "Cosmos Laundromat"
                    )
                ],
                layout: .landscape,
                onSelect: { _ in },
                onShowOthers: {}
            )
            HStack(alignment: .top, spacing: 16) {
                VesperPosterCard(
                    imageURL: nil,
                    title: "Spring",
                    subtitle: "2020 · 8 min",
                    width: 140,
                    progress: 0.36
                )
                VesperPosterCard(
                    imageURL: nil,
                    title: "Sintel",
                    subtitle: "Watched",
                    width: 140,
                    isWatched: true
                )
                VesperLandscapeCard(
                    imageURL: nil,
                    title: "Coffee Run",
                    subtitle: "1 min left",
                    progress: 0.71,
                    width: 256
                )
            }
        }
        .padding(36)
    }
}
