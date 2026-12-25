import SwiftUI

/// A video's still. Shows the smaller one while the large one loads, and keeps
/// it for older videos that have no large one.
struct PickArtwork: View {
    let video: PickVideo
    var isLarge = false
    var alignment: Alignment = .center

    var body: some View {
        let urls = isLarge ? video.artworkURLs : video.cardArtworkURLs
        VesperCachedImage(url: urls.first, alignment: alignment) {
            if urls.count > 1 {
                VesperCachedImage(url: urls.last, alignment: alignment) { empty }
            } else {
                empty
            }
        }
        .accessibilityHidden(true)
    }

    private var empty: some View { VesperTheme.placeholderFill }
}

/// Still, title and "Casey Neistat · 14 min". Tapping plays.
struct PickCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    let video: PickVideo
    var width: CGFloat?
    /// The channel's own page needs no channel name.
    var showsChannel = true

    var body: some View {
        Button {
            router.path.append(.pickPlayer(video))
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .aspectRatio(VesperTheme.backdropAspectRatio, contentMode: .fit)
                    .overlay { PickArtwork(video: video) }
                    .overlay(alignment: .bottom) {
                        if let progress {
                            VesperProgressBar(value: progress, height: VesperLayout.progressHeight)
                                .padding(12)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: VesperRadius.card, style: .continuous))
                Text(video.title)
                    .font(VesperFont.cardTitleSmall)
                    .lineSpacing(2)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 11)
                Text(showsChannel ? video.subline : video.seconds.map(PickLength.text) ?? "")
                    .font(VesperFont.cardSub)
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(1)
                    .padding(.top, 4)
            }
            .frame(maxWidth: width ?? .infinity, alignment: .leading)
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { PickMenu(video: video) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(video.title), \(video.subline)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Details") { router.path.append(.pick(video)) }
    }

    private var progress: Double? {
        guard let position = container.picks.state.positions[video.id], let seconds = video.seconds, seconds > 0
        else { return nil }
        return min(1, Double(position) / Double(seconds))
    }
}

/// Hold a card.
struct PickMenu: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    let video: PickVideo

    var body: some View {
        let isSaved = container.picks.state.isSaved(video.id)
        Button("Details", systemImage: "info.circle") { router.path.append(.pick(video)) }
        Button(isSaved ? "Remove from Library" : "Add to Library", systemImage: isSaved ? "checkmark" : "plus") {
            container.picks.setSaved(!isSaved, video)
        }
        Button("Not for me", systemImage: "hand.thumbsdown") {
            withAnimation(.easeOut(duration: 0.25)) { container.picks.notForMe(video) }
        }
    }
}

/// Play, Add to Library and one more button of the page's own.
struct PickButtons<Extra: View>: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    let video: PickVideo
    @ViewBuilder var extra: Extra

    var body: some View {
        let state = container.picks.state
        let isSaved = state.isSaved(video.id)
        HStack(spacing: 12) {
            VesperPrimaryPillButton(
                title: state.positions[video.id] == nil ? "Play" : "Resume",
                systemImage: "play.fill"
            ) {
                router.path.append(.pickPlayer(video))
            }
            VesperRoundIconButton(
                systemImage: isSaved ? "checkmark" : "plus",
                accessibilityLabel: isSaved ? "Remove from Library" : "Add to Library"
            ) {
                container.picks.setSaved(!isSaved, video)
            }
            extra
        }
    }
}

/// One of the two places a video gets a big title: YouTube titles are often
/// longer than film titles, so the size gives way before the text does.
struct PickTitle: View {
    let text: String
    let size: CGFloat
    var lines = 3

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .heavy))
            .tracking(-0.03 * size)
            .foregroundStyle(.white)
            .lineLimit(lines)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}
