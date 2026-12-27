import SwiftUI

/// One video in YouTube's own player, and nothing after it.
struct PickPlayerView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    let video: PickVideo

    private enum Problem: Equatable {
        case notReachable
        case notPlayable
    }

    @State private var isReady = false
    @State private var hasEnded = false
    @State private var problem: Problem?
    @State private var seconds = 0
    @State private var duration = 0
    @State private var keptSeconds = 0
    @State private var startSeconds: Int?
    @State private var attempt = 0

    private var picks: PicksModel { container.picks }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let bars: CGFloat = 81
            let playerHeight = min(proxy.size.width * 9 / 16, max(120, proxy.size.height - bars * 2))
            ZStack {
                Color.black.ignoresSafeArea()
                player
                    .frame(width: proxy.size.width, height: playerHeight)
                VStack(spacing: 0) {
                    header(layout: layout).frame(height: bars)
                    Spacer(minLength: 0)
                    footer(layout: layout).frame(height: bars)
                }
                .padding(.vertical, layout == .landscape ? 0 : 14)
            }
        }
        .onAppear {
            guard startSeconds == nil else { return }
            startSeconds = picks.state.positions[video.id] ?? 0
        }
        .onDisappear(perform: close)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { keepPosition() }
        }
    }

    // MARK: - Player

    @ViewBuilder
    private var player: some View {
        if hasEnded {
            finishedCard
        } else if let problem {
            problemCard(problem)
        } else if let startSeconds {
            YouTubePlayerWebView(videoID: video.id, startSeconds: startSeconds, onEvent: handle)
                .id(attempt)
                .accessibilityLabel(video.title)
                .overlay {
                    if !isReady { ProgressView().controlSize(.large).tint(.white) }
                }
                .task(id: attempt) {
                    try? await Task.sleep(for: .seconds(20))
                    if !Task.isCancelled, !isReady { problem = .notReachable }
                }
        }
    }

    private func handle(_ event: YouTubePlayerEvent) {
        switch event {
        case .ready:
            isReady = true
        case .time(let now, let length):
            isReady = true
            seconds = Int(now)
            duration = Int(length)
            if abs(seconds - keptSeconds) >= 20 { keepPosition() }
        case .ended:
            hasEnded = true
            picks.finished(video)
        case .failed(let code):
            problem = code == 0 ? .notReachable : .notPlayable
        }
    }

    private func keepPosition() {
        guard !hasEnded, seconds >= 10 else { return }
        keptSeconds = seconds
        picks.setPosition(seconds, of: video)
    }

    private func close() {
        guard !hasEnded, problem == nil else { return }
        picks.stopped(video, at: seconds, duration: duration)
    }

    private func openInYouTube() {
        keepPosition()
        if let url = video.youTubeURL(at: hasEnded ? 0 : seconds) { openURL(url) }
    }

    private func tryAgain() {
        problem = nil
        isReady = false
        startSeconds = seconds > 0 ? seconds : startSeconds
        attempt += 1
    }

    // MARK: - Instead of the player

    private var finishedCard: some View {
        ZStack {
            PickArtwork(video: video, isLarge: true).opacity(0.35)
            VStack(spacing: 24) {
                Text("That’s the end")
                    .font(VesperFont.dialogTitle)
                    .foregroundStyle(.white)
                HStack(spacing: 14) {
                    PickLoveButton(video: video)
                    PickNotForMeButton(video: video)
                }
                HStack(spacing: 12) {
                    VesperPrimaryPillButton(title: "Done") { router.goBack() }
                    VesperGlassPillButton(title: "Watch again") {
                        hasEnded = false
                        isReady = false
                        seconds = 0
                        startSeconds = 0
                        attempt += 1
                    }
                }
            }
        }
        .clipped()
    }

    private func problemCard(_ problem: Problem) -> some View {
        VStack(spacing: 0) {
            Text(problem == .notReachable ? "Can’t reach YouTube" : "This one only plays on YouTube")
                .font(VesperFont.dialogTitle)
                .foregroundStyle(.white)
            Text(problem == .notReachable
                ? "It took too long to answer. You’ll carry on where you were."
                : "Its maker doesn’t allow it in other apps, or it was taken down.")
                .font(VesperFont.footnote)
                .foregroundStyle(VesperTheme.textSecondary)
                .padding(.top, 10)
            Group {
                if problem == .notReachable {
                    VesperPrimaryPillButton(title: "Try again", action: tryAgain)
                } else {
                    VesperPrimaryPillButton(title: "Open YouTube", action: openInYouTube)
                }
            }
            .padding(.top, 26)
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }

    // MARK: - Bars

    private func header(layout: VesperLayoutClass) -> some View {
        let isSaved = picks.state.isSaved(video.id)
        return HStack(spacing: layout == .compact ? 8 : 14) {
            VesperRoundIconButton(
                systemImage: "chevron.left",
                accessibilityLabel: "Back",
                size: VesperLayout.backButtonSize,
                fill: .subtle,
                iconSize: 19,
                iconWeight: .semibold
            ) { router.goBack() }
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(video.channelName)
                    .font(VesperFont.rowSub)
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            PickLoveButton(video: video, size: 48, fill: .subtle)
            PickNotForMeButton(video: video, size: 48, fill: .subtle)
            Button {
                picks.setSaved(!isSaved, video)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSaved ? "checkmark" : "plus")
                        .font(.system(size: 16, weight: .bold))
                    if layout != .compact { Text("Library").font(VesperFont.navLabel) }
                }
                .foregroundStyle(.white)
                .padding(.leading, 18)
                .padding(.trailing, layout == .compact ? 18 : 22)
                .frame(height: 48)
                .background(Capsule(style: .continuous).fill(VesperTheme.border))
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSaved ? "Remove from Library" : "Add to Library")
        }
        .padding(.leading, layout == .compact ? 16 : 24)
        .padding(.trailing, layout == .compact ? 16 : 32)
    }

    private func footer(layout: VesperLayoutClass) -> some View {
        HStack(spacing: 20) {
            Text(timeLeft)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
            Spacer()
            if layout != .compact {
                Text("Nothing plays after this")
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            // Only YouTube itself adds to somebody's watch history there.
            Button(action: openInYouTube) {
                Label("Open in YouTube", systemImage: "arrow.up.forward")
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .frame(minHeight: VesperLayout.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Carries on from here in your own YouTube account")
        }
        .font(VesperFont.footnote)
        .padding(.horizontal, 32)
    }

    private var timeLeft: String {
        if hasEnded { return "Finished" }
        guard duration > 0 else { return video.seconds.map(PickLength.text) ?? "" }
        let left = duration - seconds
        return left < 60 ? "Less than a minute left" : "\(PickLength.text(left)) left"
    }
}
