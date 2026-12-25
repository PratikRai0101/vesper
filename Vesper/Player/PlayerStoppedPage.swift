import SwiftUI

/// "This stream stopped": a dimmed picture of the film with what went wrong and
/// the next Stream to try.
struct PlayerStoppedPage: View {
    let controller: PlayerController
    let metrics: PlayerMetrics
    let onClose: () -> Void
    let onTryNext: () -> Void
    let onTryAgain: () -> Void
    let onChooseStream: () -> Void

    var body: some View {
        ZStack {
            dimming
            VStack(spacing: 0) {
                Spacer(minLength: 90)
                message
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, textEdge)
                Spacer(minLength: metrics.layout == .portrait ? 40 : 120)
            }
            .frame(maxHeight: .infinity)
            if metrics.layout == .landscape, !metrics.isShort {
                PlayerTimelineView(controller: controller, isInteractive: false, onScrub: { _ in })
                    .opacity(0.7)
                    .padding(.horizontal, metrics.edge)
                    .padding(.bottom, metrics.bottom)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            VesperRoundIconButton(
                systemImage: "xmark",
                accessibilityLabel: "Close",
                size: VesperLayout.backButtonSize,
                iconSize: 18,
                iconWeight: .bold,
                action: onClose
            )
            .padding(.top, metrics.top)
            .padding(.leading, metrics.topEdge)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var textEdge: CGFloat {
        switch metrics.layout {
        case .landscape: return 72
        case .portrait: return 56
        case .compact: return 24
        }
    }

    private var picture: URL? {
        TMDBImageURL.backdrop(
            controller.episode?.stillPath ?? controller.title.backdropPath,
            size: "w1280"
        )
    }

    private var dimming: some View {
        ZStack {
            // The last frame is gone once the engine has tried again.
            if let picture {
                VesperCachedImage(url: picture) { Color.black }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .accessibilityHidden(true)
            }
            Color.black.opacity(0.62)
            if metrics.layout != .landscape {
                LinearGradient(
                    colors: [.black.opacity(0), .black.opacity(0.5)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    private var message: some View {
        let next = controller.nextStreamToTry
        return VStack(alignment: .leading, spacing: 0) {
            Text(PlayerText.stoppedTitle(hasPlayed: controller.hasPlayedVideo))
                .font(.system(size: metrics.layout.isCompact ? 36 : 52, weight: .heavy))
                .tracking(-1.4)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(PlayerText.stoppedMessage(
                kind: controller.errorKind,
                message: controller.errorMessage,
                position: controller.currentTime
            ))
            .font(VesperFont.messageBody)
            .lineSpacing(5)
            .foregroundStyle(.white.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)

            FlowingButtons {
                if next != nil {
                    VesperPrimaryPillButton(
                        title: "Try the next one",
                        systemImage: "play.fill",
                        action: onTryNext
                    )
                    .keyboardShortcut(.defaultAction)
                    VesperGlassPillButton(title: "Choose a stream", action: onChooseStream)
                } else {
                    VesperPrimaryPillButton(
                        title: "Try again",
                        systemImage: "arrow.clockwise",
                        action: onTryAgain
                    )
                    .keyboardShortcut(.defaultAction)
                    VesperGlassPillButton(title: "Choose a stream", action: onChooseStream)
                }
            }
            .padding(.top, 28)

            HStack(spacing: 18) {
                if let next {
                    Text(PlayerText.nextStream(next))
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    VesperQuietButton(title: "Try this one again", action: onTryAgain)
                } else {
                    Text("There’s no other stream to try right now.")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .frame(minHeight: VesperLayout.minTapTarget)
            .padding(.top, 10)
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

/// Buttons side by side, or below each other when the window is too narrow.
struct FlowingButtons<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { content }
            VStack(alignment: .leading, spacing: 12) { content }
        }
    }
}
