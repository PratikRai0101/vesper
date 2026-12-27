import SwiftUI

// MARK: - Search result cards

enum SearchCopy {
    static func kindLabel(_ title: Title) -> String {
        title.kind == .movie ? "Film" : "Series"
    }

    /// "Film · 2015 · 12 min"
    static func facts(_ title: Title) -> String {
        var parts: [String] = [kindLabel(title)]
        if let year = VesperFormat.year(from: title.releaseDate) {
            parts.append(year)
        }
        if let runtime = VesperFormat.minutesText(title.runtimeMinutes) {
            parts.append(runtime)
        }
        return parts.joined(separator: " · ")
    }

    static func durationLine(_ title: Title) -> String {
        if let runtime = VesperFormat.minutesText(title.runtimeMinutes) {
            return runtime
        }
        if let year = VesperFormat.year(from: title.releaseDate) {
            return year
        }
        return kindLabel(title)
    }

    static func wideItem(_ ranked: RankedTitle) -> VesperWideCardItem {
        wideItem(ranked.title, id: ranked.identity.key)
    }

    static func wideItem(_ title: Title, id: String? = nil) -> VesperWideCardItem {
        VesperWideCardItem(
            id: id ?? TitleIdentity(title: title).key,
            imageURL: TMDBImageURL.backdrop(title.backdropPath, size: "w780")
                ?? TMDBImageURL.poster(title.posterPath, size: "w500"),
            eyebrow: kindLabel(title),
            title: title.name,
            subtitle: durationLine(title),
            accessibilityLabel: "\(kindLabel(title)), \(title.name), \(durationLine(title))"
        )
    }
}

/// First search answer: large still with a dark bottom gradient and the
/// Title written over it.
struct SearchFeaturedResultCard: View {
    let title: Title
    let layout: VesperLayoutClass
    var fixedWidth: CGFloat? = nil

    private var aspectRatio: CGFloat {
        switch layout {
        case .landscape: return 560.0 / 264.0
        case .portrait: return 754.0 / 330.0
        case .compact: return 16.0 / 9.0
        }
    }

    /// Without a wide still the poster stands at the right, clear of the name.
    private var showsPoster: Bool {
        title.backdropPath == nil && title.posterPath != nil
    }

    private var cornerRadius: CGFloat {
        layout == .landscape ? 16 : 18
    }

    private var imageURL: URL? {
        TMDBImageURL.backdrop(title.backdropPath, size: "w780")
            ?? TMDBImageURL.poster(title.posterPath, size: "w780")
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            VesperArtworkView(
                url: imageURL,
                cornerRadius: cornerRadius,
                placeholderIcon: "photo",
                wholePicture: .trailing
            )
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.40),
                    .init(color: .black.opacity(0.86), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .opacity(showsPoster ? 0 : 1)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

            GeometryReader { proxy in
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.name)
                        .font(.system(
                            size: layout == .portrait ? 30 : (layout == .compact ? 24 : 26),
                            weight: .heavy
                        ))
                        .tracking(layout == .portrait ? -0.60 : -0.52)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(SearchCopy.facts(title))
                        .font(.system(size: layout == .portrait ? 16 : 15))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.leading, layout == .portrait ? 24 : 22)
                .padding(.trailing, 22)
                .padding(.bottom, layout == .portrait ? 20 : 18)
                .frame(
                    width: proxy.size.width
                        - (showsPoster ? proxy.size.height * VesperTheme.posterAspectRatio : 0),
                    height: proxy.size.height,
                    alignment: .bottomLeading
                )
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .frame(width: fixedWidth)
        .frame(maxWidth: fixedWidth == nil ? .infinity : nil, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title.name), \(SearchCopy.facts(title))")
    }
}

/// Smaller search answer: 16:9 still, title and one facts line underneath.
struct SearchSmallResultCard: View {
    let title: Title
    var fixedWidth: CGFloat? = nil

    private var imageURL: URL? {
        TMDBImageURL.backdrop(title.backdropPath, size: "w780")
            ?? TMDBImageURL.poster(title.posterPath, size: "w500")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VesperArtworkView(
                url: imageURL,
                cornerRadius: VesperRadius.card,
                placeholderIcon: "photo"
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)

            Text(title.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)

            Text(SearchCopy.facts(title))
                .font(.system(size: 14))
                .foregroundStyle(VesperTheme.onDarkSecondary)
                .lineLimit(1)
                .padding(.top, 3)
        }
        .frame(width: fixedWidth, alignment: .leading)
        .frame(maxWidth: fixedWidth == nil ? .infinity : nil, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title.name), \(SearchCopy.facts(title))")
    }
}

/// The same for a video: "LEMMiNO · 29 min" underneath.
struct SearchVideoResultCard: View {
    let video: PickVideo

    var body: some View {
        VesperLandscapeCard(imageURL: video.cardArtworkURLs.first, title: video.title, subtitle: video.subline)
    }
}

// MARK: - Empty and unavailable states

struct SearchEmptyStateView: View {
    let copy: SearchEmptyCopy
    let layout: VesperLayoutClass
    var onSuggestion: (String) -> Void = { _ in }
    var onAction: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(copy.title)
                .font(.system(size: 34, weight: .heavy))
                .tracking(-1.02)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if let suggestion = copy.suggestion, !suggestion.isEmpty {
                HStack(spacing: 14) {
                    Text("Did you mean")
                        .font(.system(size: 17))
                        .foregroundStyle(VesperTheme.onDarkSecondary)
                    Button {
                        onSuggestion(suggestion)
                    } label: {
                        Text(suggestion)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 24)
                            .frame(minHeight: 48)
                            .background(Capsule(style: .continuous).fill(Color.white))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search for \(suggestion)")
                }
                .padding(.top, 20)
            } else if let message = copy.message, !message.isEmpty {
                Text(message)
                    .font(.system(size: 17))
                    .lineSpacing(4)
                    .foregroundStyle(VesperTheme.onDarkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }

            if let actionTitle = copy.actionTitle {
                Button(actionTitle) {
                    onAction()
                }
                .buttonStyle(VesperWhitePillButtonStyle(trailingPadding: 28, leadingPadding: 28))
                .accessibilityLabel(actionTitle)
                .padding(.top, 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#Preview("Search cards") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 22) {
            SearchFeaturedResultCard(
                title: Title(tmdbID: 1, name: "Cosmos Laundromat", releaseDate: "2015-01-01", runtimeMinutes: 12),
                layout: .landscape,
                fixedWidth: 560
            )
            HStack(alignment: .top, spacing: 22) {
                SearchSmallResultCard(
                    title: Title(tmdbID: 2, name: "Coffee Run", releaseDate: "2020-01-01", runtimeMinutes: 3),
                    fixedWidth: 256
                )
                SearchSmallResultCard(
                    title: Title(tmdbID: 3, name: "Spring", kind: .series, releaseDate: "2019-01-01", runtimeMinutes: 6),
                    fixedWidth: 256
                )
            }
            SearchEmptyStateView(
                copy: SearchEmptyCopy(
                    style: .nothingFound,
                    title: "Nothing called “cosmso”",
                    message: nil,
                    suggestion: "cosmos",
                    actionTitle: nil
                ),
                layout: .landscape
            )
        }
        .padding(48)
    }
    .frame(width: 1194, height: 900)
}
