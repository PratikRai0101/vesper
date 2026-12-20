import SwiftUI
import UIKit

/// Distraction-free full-screen iPad player: KSPlayer canvas, styled subtitle
/// overlay, touch gestures, Magic Keyboard shortcuts, torrent HUD, Skip
/// Segment / Next Episode pills, timeline with Skip Segment ranges, and sheets.
public struct VesperPlayerView: View {
    public let controller: PlayerController
    public var onClose: (() -> Void)?
    public var onPlayNextEpisode: ((Episode) -> Void)?

    @State private var showHUD = true
    @State private var showSubtitleSheet = false
    @State private var showStreamSheet = false
    @State private var interactionTick = 0

    @State private var activePill: GesturePill?
    @State private var seekFeedback: SeekFeedback?
    @State private var dragStartBrightness: Double?
    @State private var dragStartVolume: Double?
    @State private var dragIsOnRight: Bool?

    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0

    @FocusState private var keyboardFocused: Bool

    private let speedOptions: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    public init(
        controller: PlayerController,
        onClose: (() -> Void)? = nil,
        onPlayNextEpisode: ((Episode) -> Void)? = nil
    ) {
        self.controller = controller
        self.onClose = onClose
        self.onPlayNextEpisode = onPlayNextEpisode
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()

                KSPlayerContainerView(controller: controller)
                    .ignoresSafeArea()

                SubtitleOverlayView(
                    controller: controller,
                    size: proxy.size,
                    showsControls: showHUD
                )

                gestureLayer(size: proxy.size)

                Group {
                    if showsBufferingHUD {
                        bufferingHUD
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: showsBufferingHUD)

                if showHUD {
                    hud
                        .transition(.opacity)
                }

                floatingButtons

                if let feedback = seekFeedback {
                    seekFeedbackView(feedback)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                if let activePill {
                    gesturePill(activePill)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }

                if let message = controller.errorMessage {
                    playbackErrorCard(message: message)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: controller.errorMessage)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .focusable()
            .focused($keyboardFocused)
            .focusEffectDisabled()
            .onAppear {
                keyboardFocused = true
                scheduleHUDAutoHide()
            }
            .onChange(of: controller.isPlaying) { _, playing in
                if playing { scheduleHUDAutoHide() }
            }
            .task(id: HUDHideKey(
                showHUD: showHUD,
                isPlaying: controller.isPlaying,
                tick: interactionTick
            )) {
                guard showHUD, controller.isPlaying else { return }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if Task.isCancelled { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    showHUD = false
                }
            }
            .onKeyPress(.space) {
                Task { await controller.togglePlayPause() }
                bumpInteraction()
                return .handled
            }
            .onKeyPress(.leftArrow) {
                controller.seek(by: -10)
                showSeekFeedback(text: "-10s", icon: "gobackward.10")
                bumpInteraction()
                return .handled
            }
            .onKeyPress(.rightArrow) {
                controller.seek(by: 10)
                showSeekFeedback(text: "+10s", icon: "goforward.10")
                bumpInteraction()
                return .handled
            }
            .onKeyPress(.upArrow) {
                controller.adjustVolume(by: 0.1)
                showVolumePill()
                return .handled
            }
            .onKeyPress(.downArrow) {
                controller.adjustVolume(by: -0.1)
                showVolumePill()
                return .handled
            }
            .onKeyPress(.escape) {
                closePlayer()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "fF")) { _ in
                controller.toggleAspectMode()
                bumpInteraction()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "mM")) { _ in
                controller.toggleMute()
                bumpInteraction()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "pP")) { _ in
                controller.togglePictureInPicture()
                bumpInteraction()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "sS")) { _ in
                controller.skipActiveSegment()
                bumpInteraction()
                return .handled
            }
            .sheet(isPresented: $showSubtitleSheet) {
                SubtitleAndAudioSheet(controller: controller)
                    .statusBarHidden(true)
                    .persistentSystemOverlays(.hidden)
            }
            .sheet(isPresented: $showStreamSheet) {
                StreamSwitcherSheet(controller: controller)
                    .statusBarHidden(true)
                    .persistentSystemOverlays(.hidden)
            }
        }
        .ignoresSafeArea()
        .background(Color.black)
        .preferredColorScheme(.dark)
    }

    // MARK: - Gestures

    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(count: 2, coordinateSpace: .local)
                    .exclusively(before: SpatialTapGesture(count: 1, coordinateSpace: .local))
                    .onEnded { value in
                        switch value {
                        case .first(let tap):
                            handleDoubleTap(at: tap.location, width: size.width)
                        case .second:
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showHUD.toggle()
                            }
                            if showHUD {
                                bumpInteraction()
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .local)
                    .onChanged { value in
                        handleDrag(value, size: size)
                    }
                    .onEnded { _ in
                        endDrag()
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onEnded { scale in
                        if abs(scale - 1) > 0.08 {
                            controller.toggleAspectMode()
                            bumpInteraction()
                        }
                    }
            )
    }

    private func handleDoubleTap(at location: CGPoint, width: CGFloat) {
        if location.x < width / 2 {
            controller.seek(by: -10)
            showSeekFeedback(text: "-10s", icon: "gobackward.10")
        } else {
            controller.seek(by: 10)
            showSeekFeedback(text: "+10s", icon: "goforward.10")
        }
        bumpInteraction()
    }

    private func handleDrag(_ value: DragGesture.Value, size: CGSize) {
        if dragIsOnRight == nil {
            dragIsOnRight = value.startLocation.x > size.width / 2
            if dragIsOnRight == true {
                dragStartVolume = controller.volume
            } else {
                dragStartBrightness = Double(UIScreen.main.brightness)
            }
        }
        let delta = -Double(value.translation.height) / max(1, Double(size.height))
        if dragIsOnRight == true {
            let start = dragStartVolume ?? controller.volume
            let newValue = min(1, max(0, start + delta))
            controller.setVolume(newValue)
            activePill = GesturePill(
                kind: .volume,
                value: newValue,
                icon: newValue <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill"
            )
        } else {
            let start = dragStartBrightness ?? Double(UIScreen.main.brightness)
            let newValue = min(1, max(0, start + delta))
            UIScreen.main.brightness = CGFloat(newValue)
            activePill = GesturePill(
                kind: .brightness,
                value: newValue,
                icon: "sun.max.fill"
            )
        }
        bumpInteraction()
    }

    private func endDrag() {
        dragIsOnRight = nil
        dragStartBrightness = nil
        dragStartVolume = nil
        guard let pill = activePill else { return }
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if activePill == pill {
                withAnimation(.easeOut(duration: 0.2)) {
                    activePill = nil
                }
            }
        }
    }

    private func showSeekFeedback(text: String, icon: String) {
        let feedback = SeekFeedback(text: text, icon: icon)
        withAnimation(.easeOut(duration: 0.12)) {
            seekFeedback = feedback
        }
        Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            if seekFeedback == feedback {
                withAnimation(.easeOut(duration: 0.2)) {
                    seekFeedback = nil
                }
            }
        }
    }

    private func showVolumePill() {
        let pill = GesturePill(
            kind: .volume,
            value: controller.volume,
            icon: controller.isMuted || controller.volume <= 0.001
                ? "speaker.slash.fill"
                : "speaker.wave.2.fill"
        )
        activePill = pill
        bumpInteraction()
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if activePill == pill {
                withAnimation(.easeOut(duration: 0.2)) {
                    activePill = nil
                }
            }
        }
    }

    // MARK: - Overlays

    private func seekFeedbackView(_ feedback: SeekFeedback) -> some View {
        VStack(spacing: 8) {
            Image(systemName: feedback.icon)
                .font(.system(size: 44, weight: .semibold))
            Text(feedback.text)
                .font(.headline.monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 26)
        .padding(.vertical, 18)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func gesturePill(_ pill: GesturePill) -> some View {
        HStack(spacing: 10) {
            Image(systemName: pill.icon)
                .font(.system(size: 16, weight: .semibold))
            ProgressView(value: pill.value)
                .progressViewStyle(.linear)
                .tint(.white)
                .frame(width: 120)
            Text("\(Int((pill.value * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
    }

    // MARK: - Error card

    private func playbackErrorCard(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(VesperTheme.danger)
                .frame(width: 46, height: 46)
                .background(VesperTheme.danger.opacity(0.14), in: Circle())
                .overlay(
                    Circle().strokeBorder(VesperTheme.danger.opacity(0.28), lineWidth: 1)
                )
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Can't Play This Stream")
                    .font(VesperFont.headline)
                    .foregroundStyle(VesperTheme.textPrimary)
                Text(message)
                    .font(VesperFont.body)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = controller.errorDetail, !detail.isEmpty {
                    Text(detail)
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: 10) {
                Button {
                    bumpInteraction()
                    Task { await controller.retryPlayback() }
                } label: {
                    Text("Try Again")
                }
                .buttonStyle(VesperPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .accessibilityHint("Tries to prepare this Stream again from the current position.")

                Button {
                    bumpInteraction()
                    showStreamSheet = true
                } label: {
                    Text("Choose Another Stream")
                }
                .buttonStyle(VesperSecondaryButtonStyle())
                .accessibilityHint("Opens the list of other Streams for this video.")
            }
        }
        .padding(22)
        .frame(maxWidth: 460)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(VesperTheme.surface.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(VesperTheme.borderStrong, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .padding(32)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    // MARK: - HUD

    private var hud: some View {
        VStack {
            topBar
            Spacer()
            bottomBar
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 22)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            hudCircleButton(systemName: "xmark") {
                closePlayer()
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(controller.title.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let episode = controller.episode {
                    Text("\(controller.episodeLabel ?? "") · \(episode.name)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if controller.isStreamingTorrent {
                torrentPill
            }

            hudCircleButton(systemName: controller.isPictureInPictureActive ? "pip.exit" : "pip.enter") {
                controller.togglePictureInPicture()
                bumpInteraction()
            }

            hudPillButton(title: "Streams", systemName: "arrow.left.arrow.right") {
                showStreamSheet = true
                bumpInteraction()
            }

            hudCircleButton(systemName: "captions.bubble") {
                showSubtitleSheet = true
                bumpInteraction()
            }

            speedMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var torrentPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
            Text("P2P")
                .font(.caption2.weight(.bold))
            if let stats = controller.torrentStats {
                Text(speedText(stats.downloadSpeedBps))
                Label("\(stats.livePeers)", systemImage: "person.2.fill")
                Text("\(stats.bufferedPercent)%")
            } else {
                Text("Connecting…")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.45), in: Capsule())
    }

    private var speedMenu: some View {
        Menu {
            ForEach(speedOptions, id: \.self) { speed in
                Button {
                    controller.setPlaybackSpeed(speed)
                } label: {
                    if abs(controller.playbackRate - speed) < 0.001 {
                        Label(speedLabel(speed), systemImage: "checkmark")
                    } else {
                        Text(speedLabel(speed))
                    }
                }
            }
        } label: {
            Text(speedLabel(controller.playbackRate))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.12), in: Capsule())
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            scrubber
            HStack(spacing: 22) {
                Button {
                    controller.seek(by: -10)
                    showSeekFeedback(text: "-10s", icon: "gobackward.10")
                    bumpInteraction()
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 20, weight: .semibold))
                }

                Button {
                    Task { await controller.togglePlayPause() }
                    bumpInteraction()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .bold))
                        .frame(width: 42, height: 42)
                }

                Button {
                    controller.seek(by: 10)
                    showSeekFeedback(text: "+10s", icon: "goforward.10")
                    bumpInteraction()
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 20, weight: .semibold))
                }

                Spacer()

                Button {
                    controller.toggleMute()
                    showVolumePill()
                } label: {
                    Image(systemName: controller.isMuted || controller.volume <= 0.001
                        ? "speaker.slash.fill"
                        : "speaker.wave.2.fill")
                        .font(.system(size: 18, weight: .semibold))
                }

                Button {
                    controller.toggleAspectMode()
                    bumpInteraction()
                } label: {
                    Text(controller.aspectMode == .fit ? "Fit" : "Fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var scrubber: some View {
        let total = max(controller.effectiveDuration, 0.001)
        let current = isScrubbing ? scrubTime : controller.currentTime
        let progress = min(1, max(0, current / total))
        return VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let minimumBandWidth: CGFloat = 3
                ZStack(alignment: .leading) {
                    // 1. Base dark track.
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 6)

                    // 2. Cached ranges behind the played fill, like YouTube.
                    ForEach(Array(controller.cachedBarRanges.enumerated()), id: \.offset) { _, range in
                        let startFraction = CGFloat(min(1, max(0, range.lowerBound)))
                        let endFraction = CGFloat(min(1, max(0, range.upperBound)))
                        let rawWidth = max(0, (endFraction - startFraction) * width)
                        let bandWidth = min(width, max(minimumBandWidth, rawWidth))
                        let bandOffset = min(startFraction * width, max(0, width - bandWidth))
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(cachedTrackColor)
                            .frame(width: bandWidth, height: 6)
                            .offset(x: bandOffset)
                            .animation(.easeOut(duration: 0.25), value: range)
                    }

                    // 3. Skip Segment highlights along the track.
                    ForEach(controller.skipSegments) { segment in
                        let startFraction = CGFloat(min(1, max(0, segment.startTime / total)))
                        let endFraction = CGFloat(min(1, max(0, segment.endTime / total)))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(skipColor(segment.kind).opacity(0.9))
                            .frame(
                                width: max(3, (endFraction - startFraction) * width),
                                height: 6
                            )
                            .offset(x: startFraction * width)
                    }

                    // 4. Bright played progress fill + thumb handle.
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(0, CGFloat(progress) * width), height: 6)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 14, height: 14)
                        .offset(x: max(0, CGFloat(progress) * width - 7))
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            isScrubbing = true
                            let fraction = min(1, max(0, value.location.x / width))
                            scrubTime = Double(fraction) * total
                            showHUD = true
                            interactionTick += 1
                        }
                        .onEnded { value in
                            let fraction = min(1, max(0, value.location.x / width))
                            let target = Double(fraction) * total
                            scrubTime = target
                            controller.seek(to: target)
                            isScrubbing = false
                            bumpInteraction()
                        }
                )
            }
            .frame(height: 20)

            HStack(spacing: 8) {
                Text(timecode(current))
                if controller.cachedAheadSeconds > 0 {
                    cacheIndicator
                        .transition(.opacity)
                }
                Spacer(minLength: 8)
                Text("-" + timecode(max(0, total - current)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .animation(.easeInOut(duration: 0.2), value: controller.cachedAheadSeconds > 0)
        }
    }

    // MARK: - Cached / buffering indicators

    private var showsBufferingHUD: Bool {
        controller.isRecoveringFromDrop
            || controller.isPreparingForViewer
            || controller.pendingSeekTarget != nil
            || (controller.isBuffering && !controller.isPlaying)
    }

    private var bufferingHUDText: String {
        if controller.isRecoveringFromDrop {
            return "Reconnecting…"
        }
        if let waiting = controller.torrentWaitDescription {
            return waiting
        }
        if controller.isPreparingForViewer {
            return "Opening the video…"
        }
        if let target = controller.pendingSeekTarget {
            return "Seeking to \(timecode(target))…"
        }
        if controller.isStreamingTorrent, let stats = controller.torrentStats {
            let peerWord = stats.livePeers == 1 ? "peer" : "peers"
            return "Buffering… · \(speedText(stats.downloadSpeedBps)) · \(stats.livePeers) \(peerWord)"
        }
        return "Buffering…"
    }

    private var bufferingHUD: some View {
        HStack(spacing: 10) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(0.95)
            Text(bufferingHUDText)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(bufferingHUDText.replacingOccurrences(of: "…", with: ""))
    }

    /// Bright neutral cached fill for direct HTTP; warm amber for P2P cache.
    private var cachedTrackColor: Color {
        if controller.isStreamingTorrent {
            return Color(hex: "#E8B25C").opacity(0.75)
        }
        return Color.white.opacity(0.45)
    }

    private var cacheDotColor: Color {
        controller.isStreamingTorrent ? Color(hex: "#E8B25C") : Color.white.opacity(0.72)
    }

    private var cacheIndicator: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(cacheDotColor)
                .frame(width: 5, height: 5)
            Text(cacheIndicatorText)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.80))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(Color.white.opacity(0.10), in: Capsule())
        .accessibilityLabel("Cached \(cachedAheadLabel(controller.cachedAheadSeconds)) ahead")
    }

    private var cacheIndicatorText: String {
        var text = "Cached +\(cachedAheadLabel(controller.cachedAheadSeconds))"
        if controller.isStreamingTorrent {
            let percent = controller.torrentStats?.bufferedPercent
                ?? Int((controller.bufferedTimeFraction * 100).rounded())
            text += " · \(percent)%"
        }
        return text
    }

    private func cachedAheadLabel(_ seconds: TimeInterval) -> String {
        let whole = Int(max(1, seconds.rounded()))
        if whole >= 3600 {
            return timecode(TimeInterval(whole))
        }
        if whole >= 60 {
            let minutes = whole / 60
            let secs = whole % 60
            return secs == 0 ? "\(minutes)m" : "\(minutes)m \(secs)s"
        }
        return "\(whole)s"
    }

    private var floatingButtons: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .trailing, spacing: 10) {
                    if let next = controller.nextEpisode, controller.shouldShowNextEpisodePrompt {
                        Button {
                            onPlayNextEpisode?(next)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "forward.end.fill")
                                Text(nextEpisodeButtonTitle(next))
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }

                    if let segment = controller.activeSkipSegment {
                        Button {
                            controller.skipActiveSegment()
                            bumpInteraction()
                        } label: {
                            HStack(spacing: 8) {
                                Text(skipButtonTitle(segment.kind))
                                Image(systemName: "forward.end.fill")
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.trailing, 24)
                .padding(.bottom, 150)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: controller.activeSkipSegment?.id)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: controller.shouldShowNextEpisodePrompt)
    }

    private func hudCircleButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(Color.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func hudPillButton(title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemName)
                Text(title)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func closePlayer() {
        Task {
            await controller.close()
            onClose?()
        }
    }

    private func bumpInteraction() {
        interactionTick += 1
    }

    private func scheduleHUDAutoHide() {
        interactionTick += 1
    }

    private func skipButtonTitle(_ kind: SkipSegmentKind) -> String {
        switch kind {
        case .intro: return "Skip Intro"
        case .recap: return "Skip Recap"
        case .outro: return "Skip Outro"
        }
    }

    private func nextEpisodeButtonTitle(_ episode: Episode) -> String {
        if controller.duration > 0 {
            let seconds = Int(controller.nextEpisodeCountdown.rounded(.up))
            return "Next Episode · \(seconds)s"
        }
        return "Next Episode"
    }

    private func skipColor(_ kind: SkipSegmentKind) -> Color {
        switch kind {
        case .intro: return .blue
        case .recap: return .teal
        case .outro: return .orange
        }
    }

    private func speedLabel(_ speed: Double) -> String {
        if abs(speed.rounded() - speed) < 0.001 {
            return "\(Int(speed))x"
        }
        return String(format: "%.2gx", speed)
    }

    private func speedText(_ bps: Int64) -> String {
        let value = Double(max(0, bps))
        if value >= 1_048_576 {
            return String(format: "%.1f MB/s", value / 1_048_576)
        }
        if value >= 1024 {
            return String(format: "%.0f KB/s", value / 1024)
        }
        return "\(Int(value)) B/s"
    }

    private func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

private struct HUDHideKey: Equatable {
    var showHUD: Bool
    var isPlaying: Bool
    var tick: Int
}

private struct GesturePill: Equatable {
    enum Kind {
        case brightness
        case volume
    }

    var kind: Kind
    var value: Double
    var icon: String
}

private struct SeekFeedback: Equatable {
    var id = UUID()
    var text: String
    var icon: String
}

extension Color {
    init(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        if cleaned.count == 3 {
            cleaned = cleaned.map { "\($0)\($0)" }.joined()
        }
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let red, green, blue, alpha: Double
        if cleaned.count == 8 {
            red = Double((value >> 24) & 0xFF) / 255.0
            green = Double((value >> 16) & 0xFF) / 255.0
            blue = Double((value >> 8) & 0xFF) / 255.0
            alpha = Double(value & 0xFF) / 255.0
        } else {
            red = Double((value >> 16) & 0xFF) / 255.0
            green = Double((value >> 8) & 0xFF) / 255.0
            blue = Double(value & 0xFF) / 255.0
            alpha = 1.0
        }
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}
