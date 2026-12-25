import SwiftUI

/// The bar at the bottom of the player: played white, loaded grey like
/// YouTube, small gaps where Skip Segments start and end. Dragging anywhere on
/// it looks for a moment; letting go plays from there.
struct PlayerTimelineView: View {
    let controller: PlayerController
    let isInteractive: Bool
    let onScrub: (TimeInterval?) -> Void

    @State private var scrubTime: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let barHeight: CGFloat = 8
    private static let scrubbingBarHeight: CGFloat = 14
    private static let touchHeight: CGFloat = 44
    private static let timeFont = Font.system(size: 15, weight: .semibold).monospacedDigit()

    private var total: TimeInterval { max(controller.effectiveDuration, 0.001) }
    private var shownTime: TimeInterval { scrubTime ?? controller.currentTime }
    private var isScrubbing: Bool { scrubTime != nil }

    var body: some View {
        ZStack {
            // Keeps the room, so buttons above the bar stay where they are.
            VStack(spacing: 11) {
                Color.clear.frame(height: Self.barHeight)
                Text(verbatim: "0:00").font(Self.timeFont).hidden()
            }
            .accessibilityHidden(true)
            // The position changes several times a second. Behind hidden
            // controls that would redraw the player for the whole film.
            if isInteractive {
                bar.transition(.opacity)
            }
        }
    }

    private var bar: some View {
        VStack(spacing: 11) {
            GeometryReader { proxy in
                track(width: max(proxy.size.width, 1))
            }
            .frame(height: Self.barHeight)

            HStack {
                Text(PlayerText.time(shownTime))
                Spacer(minLength: 8)
                Text(PlayerText.remaining(max(0, controller.effectiveDuration - shownTime)))
            }
            .font(Self.timeFont)
            .foregroundStyle(.white)
            .accessibilityHidden(true)
        }
    }

    private func track(width: CGFloat) -> some View {
        let height = isScrubbing ? Self.scrubbingBarHeight : Self.barHeight
        let played = fraction(shownTime) * width
        return ZStack(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.24))
            ForEach(Array(controller.cachedBarRanges.enumerated()), id: \.offset) { _, range in
                let start = min(1, max(0, range.lowerBound)) * width
                let end = min(1, max(0, range.upperBound)) * width
                Rectangle()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: max(3, end - start))
                    .offset(x: min(start, width - 3))
            }
            Rectangle()
                .fill(Color.white)
                .frame(width: played)
            ForEach(controller.skipSegments) { segment in
                gap(at: segment.startTime, width: width)
                gap(at: segment.endTime, width: width)
            }
        }
        .frame(width: width, height: height)
        .clipShape(Capsule(style: .continuous))
        .frame(height: Self.barHeight)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isScrubbing)
        .overlay(alignment: .topLeading) {
            if let scrubTime {
                timeBubble(scrubTime)
                    .position(x: min(max(played, 40), max(40, width - 40)), y: -34)
                    .transition(.opacity)
            }
        }
        .overlay {
            Color.clear
                .frame(height: Self.touchHeight)
                .contentShape(Rectangle())
                .gesture(scrubGesture(width: width))
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(
            "\(PlayerText.length(controller.currentTime)) of \(PlayerText.length(controller.effectiveDuration))"
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: controller.seek(by: 10)
            case .decrement: controller.seek(by: -10)
            @unknown default: break
            }
        }
    }

    @ViewBuilder
    private func gap(at time: TimeInterval, width: CGFloat) -> some View {
        let position = fraction(time)
        if position > 0.004, position < 0.996 {
            Rectangle()
                .fill(Color.black.opacity(0.75))
                .frame(width: 2)
                .offset(x: position * width - 1)
        }
    }

    private func timeBubble(_ time: TimeInterval) -> some View {
        Text(PlayerText.time(time))
            .font(.system(size: 17, weight: .bold).monospacedDigit())
            .foregroundStyle(.black)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Capsule(style: .continuous).fill(Color.white))
    }

    private func fraction(_ time: TimeInterval) -> CGFloat {
        CGFloat(min(1, max(0, time / total)))
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard controller.effectiveDuration > 0 else { return }
                let time = Double(min(1, max(0, value.location.x / width))) * total
                scrubTime = time
                onScrub(time)
            }
            .onEnded { value in
                guard controller.effectiveDuration > 0 else { return }
                let time = Double(min(1, max(0, value.location.x / width))) * total
                controller.seek(to: time)
                scrubTime = nil
                onScrub(nil)
            }
    }
}
