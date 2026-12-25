import SwiftUI

/// Sizes of the player boards: iPad on its side, upright, and small windows.
struct PlayerMetrics: Equatable {
    let layout: VesperLayoutClass
    let isShort: Bool

    init(size: CGSize) {
        layout = VesperLayoutClass(width: size.width)
        isShort = size.height < 560
    }

    var edge: CGFloat { layout.isCompact ? 20 : 40 }
    var topEdge: CGFloat { layout.isCompact ? 20 : 32 }
    var top: CGFloat { layout.isCompact || isShort ? 18 : 26 }
    var bottom: CGFloat {
        if isShort { return 22 }
        return layout == .portrait ? 44 : 36
    }
    var centreGap: CGFloat {
        switch layout {
        case .landscape: return 64
        case .portrait: return 56
        case .compact: return 24
        }
    }
    var playSize: CGFloat { layout.isCompact || isShort ? 84 : 104 }
    var skipSize: CGFloat { layout.isCompact || isShort ? 60 : 72 }
    /// How far subtitles move up while the controls are visible.
    var subtitleInset: CGFloat { bottom + 128 }
}

enum PlayerPanel: String, Equatable {
    case subtitles
    case streams
    case more
}

/// Close button and the glass capsule with subtitles, streams, picture in
/// picture, the lock and "…".
struct PlayerTopBar: View {
    let controller: PlayerController
    let metrics: PlayerMetrics
    let onClose: () -> Void
    let onPanel: (PlayerPanel) -> Void
    let onPictureInPicture: () -> Void
    let onLock: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VesperRoundIconButton(
                systemImage: "xmark",
                accessibilityLabel: "Close",
                size: VesperLayout.backButtonSize,
                iconSize: 18,
                iconWeight: .bold,
                action: onClose
            )
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                capsuleButton("captions.bubble", label: "Subtitles and audio") { onPanel(.subtitles) }
                capsuleButton("arrow.left.arrow.right", label: "Change stream") { onPanel(.streams) }
                capsuleButton(
                    controller.isPictureInPictureActive ? "pip.exit" : "pip.enter",
                    label: controller.isPictureInPictureActive
                        ? "Leave picture in picture" : "Picture in picture",
                    action: onPictureInPicture
                )
                capsuleButton("lock.open", label: "Lock the player", action: onLock)
                capsuleButton("ellipsis", label: "Speed, sound and fit") { onPanel(.more) }
            }
            .padding(.horizontal, 5)
            .vesperGlass(in: Capsule(style: .continuous))
        }
        .padding(.top, metrics.top)
        .padding(.horizontal, metrics.topEdge)
    }

    private func capsuleButton(
        _ systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: metrics.layout.isCompact ? 42 : 50, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Back 10, play or pause, forward 10. A turning ring around the big button
/// says that the video is loading.
struct PlayerCentreControls: View {
    let controller: PlayerController
    let metrics: PlayerMetrics
    let onSeek: (Double) -> Void
    let onPlayPause: () -> Void

    var body: some View {
        HStack(spacing: metrics.centreGap) {
            skipButton("gobackward.10", label: "Back 10 seconds") { onSeek(-10) }
            Button(action: onPlayPause) {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: metrics.playSize * 0.40, weight: .bold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .offset(x: controller.isPlaying ? 0 : 3)
                    .frame(width: metrics.playSize, height: metrics.playSize)
                    .vesperGlass(in: Circle())
                    .overlay {
                        if controller.isWaitingForVideo {
                            PlayerWaitingRing()
                                .transition(.opacity)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
            skipButton("goforward.10", label: "Forward 10 seconds") { onSeek(10) }
        }
    }

    private func skipButton(
        _ systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: metrics.skipSize * 0.5, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 8)
                .frame(width: metrics.skipSize, height: metrics.skipSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct PlayerWaitingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTurning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.26)
            .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            .padding(2)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
                    isTurning = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// Title, bar and times. The white "Skip Intro" and "Next Episode" buttons
/// stay in the same place while the rest is hidden.
struct PlayerBottomBlock: View {
    let controller: PlayerController
    let metrics: PlayerMetrics
    let showsControls: Bool
    let isOpeningNextEpisode: Bool
    let onScrub: (TimeInterval?) -> Void
    let onSkip: () -> Void
    let onNextEpisode: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(controller.title.name)
                        .font(.system(size: 26, weight: metrics.layout == .portrait ? .heavy : .bold))
                        .tracking(-0.4)
                        .foregroundStyle(.white)
                        .lineLimit(metrics.layout.isCompact ? 1 : 2)
                    Text(subline)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .modifier(HiddenWithControls(isVisible: showsControls))
                Spacer(minLength: 8)
                promptButtons
            }
            PlayerTimelineView(
                controller: controller,
                isInteractive: showsControls,
                onScrub: onScrub
            )
        }
        .padding(.horizontal, metrics.edge)
        .padding(.bottom, metrics.bottom)
    }

    private var subline: String {
        PlayerText.subline(
            title: controller.title,
            episode: controller.episode,
            stream: controller.currentStream.stream
        )
    }

    @ViewBuilder
    private var promptButtons: some View {
        let offersNext = controller.nextEpisode != nil && controller.shouldShowNextEpisodePrompt
        HStack(spacing: 12) {
            if let segment = controller.activeSkipSegment {
                Button(PlayerText.skipTitle(segment.kind), action: onSkip)
                    .buttonStyle(PlayerPromptButtonStyle(isPrimary: !offersNext))
                    .transition(.opacity)
            }
            if offersNext {
                Button(action: onNextEpisode) {
                    HStack(spacing: 9) {
                        if isOpeningNextEpisode {
                            ProgressView().controlSize(.small).tint(.black)
                        }
                        Text(isOpeningNextEpisode ? "Opening…" : "Next Episode")
                    }
                }
                .buttonStyle(PlayerPromptButtonStyle(isPrimary: true))
                .disabled(isOpeningNextEpisode)
                .transition(.opacity)
            }
        }
        .fixedSize()
        .animation(.easeOut(duration: 0.2), value: controller.activeSkipSegment?.id)
        .animation(.easeOut(duration: 0.2), value: offersNext)
    }
}

private struct HiddenWithControls: ViewModifier {
    let isVisible: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

/// 48 pt pill over the picture: white, or glass next to a white one.
struct PlayerPromptButtonStyle: ButtonStyle {
    var isPrimary = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(isPrimary ? Color.black : Color.white)
            .padding(.horizontal, 24)
            .frame(height: 48)
            .background {
                if isPrimary {
                    Capsule(style: .continuous).fill(Color.white)
                } else {
                    VesperGlassBackground(shape: Capsule(style: .continuous))
                }
            }
            .contentShape(Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.84 : 1)
    }
}

/// Darkens the top and bottom so white text stays readable on bright scenes.
struct PlayerScrims: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.55), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 170)
            Spacer(minLength: 0)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.50), location: 0.5),
                    .init(color: .black.opacity(0.88), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 340)
        }
        .allowsHitTesting(false)
    }
}
