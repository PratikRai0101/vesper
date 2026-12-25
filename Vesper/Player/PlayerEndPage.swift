import SwiftUI

/// "You finished …": rest first, then at most three things to carry on with.
/// Nothing starts by itself.
struct PlayerEndPage: View {
    let title: Title
    let episode: Episode?
    let items: [OneMoreItem]
    let isLoved: Bool
    let metrics: PlayerMetrics
    let size: CGSize
    /// The card that is being opened.
    let openingID: String?
    let notice: String?
    let onDone: () -> Void
    let onLove: () -> Void
    let onWatchAgain: () -> Void
    let onSelect: (OneMoreItem) -> Void

    private var margin: CGFloat { metrics.layout.horizontalMargin }

    var body: some View {
        ZStack(alignment: .topLeading) {
            backdrop
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero
                        .padding(.top, heroTop)
                    Spacer(minLength: 32)
                    if !items.isEmpty { oneMore }
                }
                .padding(.horizontal, margin)
                .padding(.bottom, metrics.isShort ? 24 : 34)
                .frame(maxWidth: .infinity, minHeight: size.height, alignment: .topLeading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            VesperRoundIconButton(
                systemImage: "xmark",
                accessibilityLabel: "Close",
                size: VesperLayout.backButtonSize,
                iconSize: 18,
                iconWeight: .bold,
                action: onDone
            )
            .padding(.top, metrics.top)
            .padding(.leading, metrics.topEdge)
        }
        .frame(width: size.width, height: size.height)
        .background(Color.black)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var heroTop: CGFloat {
        if metrics.isShort { return 90 }
        switch metrics.layout {
        case .landscape: return min(176, size.height * 0.21)
        case .portrait: return size.height * 0.40
        case .compact: return 120
        }
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack {
            VesperCachedImage(
                url: TMDBImageURL.backdrop(title.backdropPath, size: "w1280")
            ) { Color.black }
            .frame(
                width: size.width,
                height: metrics.layout == .landscape ? size.height : size.height * 0.62
            )
            .frame(maxHeight: .infinity, alignment: .top)
            Color.black.opacity(0.18)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.30), location: 0),
                    .init(color: .clear, location: 0.18),
                    .init(color: .black.opacity(0.45), location: 0.46),
                    .init(color: .black, location: metrics.layout == .landscape ? 0.92 : 0.62)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                colors: [.black.opacity(0.55), .clear],
                startPoint: .leading,
                endPoint: UnitPoint(x: 0.6, y: 0.5)
            )
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .accessibilityHidden(true)
    }

    // MARK: - What just ended

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.86))
            logoOrName
                .padding(.top, 10)
            FlowingButtons {
                Button("Done for tonight", action: onDone)
                    .buttonStyle(VesperWhitePillButtonStyle())
                HStack(spacing: 12) {
                    VesperRoundIconButton(
                        systemImage: isLoved ? "heart.fill" : "heart",
                        accessibilityLabel: isLoved ? "Loved" : "Love it",
                        action: onLove
                    )
                    VesperRoundIconButton(
                        systemImage: "arrow.counterclockwise",
                        accessibilityLabel: "Watch again",
                        action: onWatchAgain
                    )
                }
            }
            .padding(.top, 24)
            if let notice {
                Text(notice)
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.86))
                    .padding(.top, 16)
                    .transition(.opacity)
            }
        }
    }

    private var eyebrow: String {
        guard let episode else { return "You finished" }
        return "You finished \(PlayerText.episodeTag(episode)) of"
    }

    @ViewBuilder
    private var logoOrName: some View {
        if let logo = title.logoPath, let url = TMDBImageURL.logo(logo, size: "w500") {
            VesperCachedImage(url: url, contentMode: .fit, alignment: .leading) { name }
                .frame(
                    width: metrics.layout.isCompact ? 260 : 380,
                    height: metrics.layout.isCompact ? 80 : 110,
                    alignment: .leading
                )
                .accessibilityLabel(title.name)
        } else {
            name
        }
    }

    private var name: some View {
        Text(title.name)
            .font(.system(size: metrics.layout.isCompact ? 42 : 66, weight: .heavy))
            .tracking(-1.4)
            .foregroundStyle(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: 620, alignment: .leading)
    }

    // MARK: - Or one more

    /// Video thumbnails carry text up to their edges, so they are shown whole.
    private var hasVideo: Bool {
        items.contains { if case .video = $0.target { true } else { false } }
    }

    private var oneMore: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Or one more")
                .font(VesperFont.sectionTitle)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            if metrics.layout.isCompact {
                VStack(spacing: 22) { cards }
            } else {
                HStack(alignment: .top, spacing: metrics.layout == .landscape ? 21 : 17) { cards }
            }
        }
    }

    private var cardWidth: CGFloat? {
        switch metrics.layout {
        case .landscape: return min(352, (size.width - margin * 2 - 42) / 3)
        case .portrait: return (size.width - margin * 2 - 34) / 3
        case .compact: return nil
        }
    }

    @ViewBuilder
    private var cards: some View {
        ForEach(items) { item in
            Button {
                onSelect(item)
            } label: {
                VesperLandscapeCard(
                    imageURL: item.imageURL,
                    title: item.name,
                    eyebrow: item.label,
                    subtitle: item.detail,
                    width: cardWidth,
                    titleSize: 17,
                    titleWeight: .bold,
                    titleLines: 2,
                    artworkAspectRatio: metrics.layout == .landscape && !hasVideo
                        ? 352.0 / 170.0 : 16.0 / 9.0
                )
                .overlay(alignment: .top) {
                    if openingID == item.id {
                        ProgressView().tint(.white).padding(.top, 60)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(openingID != nil)
        }
    }
}
