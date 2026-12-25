import SwiftUI
import UIKit

/// What the player asks the rest of the app to do.
struct PlayerActions {
    var close: () -> Void = {}
    /// Returns false when no Stream was found for the next Episode.
    var playNextEpisode: () async -> Bool = { false }
    var openTitle: (Title) -> Void = { _ in }
    var openVideo: (PickVideo) -> Void = { _ in }
    var oneMore: () async -> [OneMoreItem] = { [] }
    var isLoved: () -> Bool = { false }
    var toggleLove: () -> Void = {}
}

/// Full-screen iPad player: the video, subtitles, touch and keyboard, the
/// controls, and the pages for a Stream that stopped and for the end.
struct VesperPlayerView: View {
    let controller: PlayerController
    var actions = PlayerActions()

    @State private var showsControls = true
    @State private var isLocked = false
    @State private var panel: PlayerPanel?
    @State private var isScrubbing = false
    @State private var interactionTick = 0
    @State private var levelPill: PlayerLevelPill?
    @State private var seekFlash: PlayerSeekFlash?
    @State private var oneMoreItems: [OneMoreItem] = []
    @State private var openingID: String?
    @State private var endNotice: String?
    @FocusState private var isFocused: Bool

    private var isStopped: Bool { controller.errorMessage != nil && panel != .streams }
    private var isAtEnd: Bool { controller.didReachEnd && controller.errorMessage == nil }
    private var keepsControls: Bool {
        panel != nil || isScrubbing || UIAccessibility.isVoiceOverRunning
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let metrics = PlayerMetrics(size: size)
            ZStack {
                Color.black.ignoresSafeArea()
                KSPlayerContainerView(controller: controller)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)

                if isAtEnd {
                    endPage(metrics: metrics, size: size)
                        .transition(.opacity)
                } else {
                    playingLayers(metrics: metrics, size: size)
                    if isStopped {
                        PlayerStoppedPage(
                            controller: controller,
                            metrics: metrics,
                            onClose: actions.close,
                            onTryNext: { Task { await controller.tryNextStream() } },
                            onTryAgain: { Task { await controller.retryPlayback() } },
                            onChooseStream: { open(.streams) }
                        )
                        .transition(.opacity)
                    }
                    panelLayer(metrics: metrics, size: size)
                }
            }
            .frame(width: size.width, height: size.height)
            .animation(.easeInOut(duration: 0.25), value: controller.errorMessage)
            .animation(.easeInOut(duration: 0.35), value: isAtEnd)
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .modifier(PlayerKeyboard(handle: handleKey))
        .onAppear {
            isFocused = true
            controller.subtitleStyle = SubtitleStyle.saved()
        }
        .onChange(of: controller.subtitleStyle) { _, style in style.save() }
        .onChange(of: controller.isPlaying) { _, isPlaying in
            if isPlaying { interactionTick += 1 }
        }
        .onChange(of: isAtEnd) { _, atEnd in
            if atEnd { panel = nil } else { showControls() }
        }
        // Those pages have buttons that must work.
        .onChange(of: isAtEnd || isStopped) { _, needsTouch in
            if needsTouch { isLocked = false }
        }
        // While locked, leaving the app takes a second swipe.
        .defersSystemGestures(on: isLocked ? .all : [])
        .task(id: HideKey(
            isWaitingToHide: showsControls && controller.isPlaying && !keepsControls,
            tick: interactionTick
        )) {
            guard showsControls, controller.isPlaying, !keepsControls else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { showsControls = false }
        }
        .task(id: controller.isNearEnd) {
            guard controller.isNearEnd, oneMoreItems.isEmpty else { return }
            let items = await actions.oneMore()
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { oneMoreItems = items }
        }
    }

    // MARK: - While playing

    @ViewBuilder
    private func playingLayers(metrics: PlayerMetrics, size: CGSize) -> some View {
        if !isStopped {
            PlayerScrims()
                .opacity(showsControls ? 1 : 0)
        }
        SubtitleOverlayView(
            controller: controller,
            size: size,
            showsControls: showsControls && !isStopped,
            controlsInset: metrics.subtitleInset,
            trailingInset: panel != nil && panel != .more && metrics.layout == .landscape
                ? PlayerPanelView<EmptyView>.width(metrics: metrics, size: size) : 0
        )
        if isLocked {
            waitingPill(metrics: metrics)
            PlayerLockLayer(metrics: metrics, onUnlock: unlock)
                .transition(.opacity)
        } else {
            PlayerGestureLayer(
                controller: controller,
                size: size,
                levelPill: $levelPill,
                onTap: toggleControls,
                onSeek: seek
            )
            .accessibilityHidden(true)
        }

        if !isStopped, !isLocked {
            PlayerCentreControls(
                controller: controller,
                metrics: metrics,
                onSeek: seek,
                onPlayPause: togglePlayPause
            )
            .modifier(FadingControls(isVisible: showsControls && !isScrubbing))
            waitingPill(metrics: metrics)
            VStack(spacing: 0) {
                PlayerTopBar(
                    controller: controller,
                    metrics: metrics,
                    onClose: actions.close,
                    onPanel: open,
                    onPictureInPicture: {
                        controller.togglePictureInPicture()
                        interactionTick += 1
                    },
                    onLock: lock
                )
                .modifier(FadingControls(isVisible: showsControls && !isScrubbing))
                Spacer(minLength: 0)
                PlayerBottomBlock(
                    controller: controller,
                    metrics: metrics,
                    showsControls: showsControls,
                    isOpeningNextEpisode: openingID != nil,
                    onScrub: scrub,
                    onSkip: {
                        controller.skipActiveSegment()
                        interactionTick += 1
                    },
                    onNextEpisode: { openNextEpisode() }
                )
            }
            flashes(metrics: metrics)
        }
    }

    @ViewBuilder
    private func waitingPill(metrics: PlayerMetrics) -> some View {
        ZStack {
            if controller.isWaitingForVideo {
                HStack(spacing: 10) {
                    if !showsControls {
                        ProgressView().tint(.white)
                    }
                    Text(controller.waitingText)
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 20)
                .frame(height: 44)
                .vesperGlass(in: Capsule(style: .continuous))
                .padding(.horizontal, 20)
                .offset(y: showsControls ? metrics.playSize / 2 + 48 : 0)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: controller.isWaitingForVideo)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func flashes(metrics: PlayerMetrics) -> some View {
        ZStack {
            if let seekFlash, !showsControls {
                PlayerSeekFlashView(flash: seekFlash)
                    .frame(maxWidth: .infinity, alignment: seekFlash.isForward ? .trailing : .leading)
                    .padding(.horizontal, metrics.layout.isCompact ? 40 : 150)
                    .transition(.opacity)
            }
            if let levelPill {
                PlayerLevelPillView(pill: levelPill)
                    .padding(.top, metrics.top + 60)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .task(id: seekFlash) {
            guard seekFlash != nil else { return }
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { seekFlash = nil }
        }
        .task(id: levelPill) {
            guard levelPill != nil else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { levelPill = nil }
        }
    }

    // MARK: - Panels

    @ViewBuilder
    private func panelLayer(metrics: PlayerMetrics, size: CGSize) -> some View {
        ZStack {
            if panel != nil {
                Color.black.opacity(0.12)
                    .contentShape(Rectangle())
                    .onTapGesture { closePanel() }
                    .accessibilityLabel("Close")
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)
            }
            let slide = AnyTransition
                .move(edge: metrics.layout == .landscape ? .trailing : .bottom)
                .combined(with: .opacity)
            switch panel {
            case .subtitles:
                PlayerPanelView(title: "Subtitles and audio", metrics: metrics, size: size, onClose: closePanel) {
                    SubtitleAndAudioPanel(controller: controller)
                }
                .transition(slide)
            case .streams:
                PlayerPanelView(title: "Change stream", metrics: metrics, size: size, onClose: closePanel) {
                    StreamSwitcherPanel(controller: controller, onSwitched: closePanel)
                }
                .transition(slide)
            case .more:
                PlayerMoreMenu(controller: controller)
                    .padding(.top, metrics.top + 58)
                    .padding(.horizontal, metrics.topEdge)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.opacity)
            case nil:
                EmptyView()
            }
        }
    }

    private func open(_ newPanel: PlayerPanel) {
        withAnimation(.easeOut(duration: 0.25)) { panel = newPanel }
    }

    private func closePanel() {
        withAnimation(.easeOut(duration: 0.2)) { panel = nil }
        interactionTick += 1
    }

    // MARK: - End

    private func endPage(metrics: PlayerMetrics, size: CGSize) -> some View {
        PlayerEndPage(
            title: controller.title,
            episode: controller.episode,
            items: oneMoreItems,
            isLoved: actions.isLoved(),
            metrics: metrics,
            size: size,
            openingID: openingID,
            notice: endNotice,
            onDone: actions.close,
            onLove: actions.toggleLove,
            onWatchAgain: { controller.watchAgain() },
            onSelect: { item in
                switch item.target {
                case .episode: openNextEpisode(cardID: item.id)
                case .title(let title): actions.openTitle(title)
                case .video(let video): actions.openVideo(video)
                }
            }
        )
    }

    private func openNextEpisode(cardID: String = "next") {
        guard openingID == nil else { return }
        openingID = cardID
        endNotice = nil
        Task {
            let started = await actions.playNextEpisode()
            openingID = nil
            if !started {
                endNotice = "No stream answered for the next episode. Try again in a moment."
            }
        }
    }

    // MARK: - Actions

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { showsControls.toggle() }
        interactionTick += 1
    }

    private func showControls() {
        withAnimation(.easeInOut(duration: 0.2)) { showsControls = true }
        interactionTick += 1
    }

    private func lock() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isLocked = true
            showsControls = false
        }
    }

    private func unlock() {
        withAnimation(.easeInOut(duration: 0.2)) { isLocked = false }
        showControls()
    }

    private func togglePlayPause() {
        Task { await controller.togglePlayPause() }
        interactionTick += 1
    }

    private func seek(by seconds: Double) {
        controller.seek(by: seconds)
        withAnimation(.easeOut(duration: 0.12)) {
            seekFlash = PlayerSeekFlash(isForward: seconds > 0)
        }
        interactionTick += 1
    }

    private func scrub(_ time: TimeInterval?) {
        let scrubbing = time != nil
        if isScrubbing != scrubbing {
            withAnimation(.easeOut(duration: 0.16)) { isScrubbing = scrubbing }
        }
        if !scrubbing { interactionTick += 1 }
    }

    private func handleKey(_ key: PlayerKey) {
        if isAtEnd {
            if key == .escape { actions.close() }
            return
        }
        switch key {
        case .playPause: togglePlayPause()
        case .back: seek(by: -10)
        case .forward: seek(by: 10)
        case .louder: changeVolume(by: 0.1)
        case .quieter: changeVolume(by: -0.1)
        case .escape: if isLocked { unlock() } else if panel != nil { closePanel() } else { actions.close() }
        case .fit: controller.toggleAspectMode()
        case .mute:
            controller.toggleMute()
            levelPill = .volume(of: controller)
        case .pictureInPicture: controller.togglePictureInPicture()
        case .skip: controller.skipActiveSegment()
        }
    }

    private func changeVolume(by delta: Double) {
        if controller.isMuted, delta > 0 { controller.setMuted(false) }
        controller.adjustVolume(by: delta)
        levelPill = .volume(of: controller)
    }
}

private struct HideKey: Equatable {
    var isWaitingToHide: Bool
    var tick: Int
}

private struct FadingControls: ViewModifier {
    let isVisible: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}
