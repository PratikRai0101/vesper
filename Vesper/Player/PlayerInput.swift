import SwiftUI
import UIKit

// MARK: - Keyboard

enum PlayerKey: Equatable {
    case playPause, back, forward, louder, quieter, escape
    case fit, mute, pictureInPicture, skip
}

/// Magic Keyboard: space, arrows, esc, F fit, M mute, P picture in picture,
/// S skip.
struct PlayerKeyboard: ViewModifier {
    let handle: (PlayerKey) -> Void

    func body(content: Content) -> some View {
        content.onKeyPress(phases: [.down, .repeat]) { press in
            guard let key = Self.key(for: press) else { return .ignored }
            handle(key)
            return .handled
        }
    }

    private static func key(for press: KeyPress) -> PlayerKey? {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch press.key {
        case .leftArrow: return .back
        case .rightArrow: return .forward
        case .upArrow: return .louder
        case .downArrow: return .quieter
        default: break
        }
        guard press.phase == .down else { return nil }
        switch press.key {
        case .space: return .playPause
        case .escape: return .escape
        default: break
        }
        switch press.characters.lowercased() {
        case "f": return .fit
        case "m": return .mute
        case "p": return .pictureInPicture
        case "s": return .skip
        default: return nil
        }
    }
}

// MARK: - Touch

/// Tap shows the controls, double tap jumps 10 seconds, a vertical drag
/// changes brightness on the left and sound on the right, a pinch fits or
/// fills the screen.
struct PlayerGestureLayer: View {
    let controller: PlayerController
    let size: CGSize
    @Binding var levelPill: PlayerLevelPill?
    let onTap: () -> Void
    let onSeek: (Double) -> Void

    @State private var drag: LevelDrag?

    private struct LevelDrag {
        /// Nil when the drag went sideways, so it changes nothing.
        let changesVolume: Bool?
        let start: Double
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(count: 2, coordinateSpace: .local)
                    .exclusively(before: SpatialTapGesture(count: 1, coordinateSpace: .local))
                    .onEnded { value in
                        switch value {
                        case .first(let tap): onSeek(tap.location.x < size.width / 2 ? -10 : 10)
                        case .second: onTap()
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .local)
                    .onChanged(changeLevel)
                    .onEnded { _ in drag = nil }
            )
            .simultaneousGesture(
                MagnifyGesture().onEnded { value in
                    if value.magnification > 1.08 {
                        controller.setAspectMode(.fill)
                    } else if value.magnification < 0.92 {
                        controller.setAspectMode(.fit)
                    }
                }
            )
    }

    private func changeLevel(_ value: DragGesture.Value) {
        if drag == nil {
            let isVertical = abs(value.translation.height) > abs(value.translation.width)
            // The top edge belongs to Control Centre and notifications.
            let startsInside = value.startLocation.y > 40
            let onRight = value.startLocation.x > size.width / 2
            drag = LevelDrag(
                changesVolume: isVertical && startsInside ? onRight : nil,
                start: onRight ? controller.volume : Double(UIScreen.main.brightness)
            )
        }
        guard let drag, let changesVolume = drag.changesVolume else { return }
        let level = min(1, max(0, drag.start - value.translation.height / max(1, size.height)))
        if changesVolume {
            if controller.isMuted, level > drag.start { controller.setMuted(false) }
            controller.setVolume(level)
            levelPill = .volume(of: controller)
        } else {
            UIScreen.main.brightness = CGFloat(level)
            levelPill = PlayerLevelPill(kind: .brightness, value: level)
        }
    }
}

// MARK: - Short messages over the picture

struct PlayerLevelPill: Equatable {
    enum Kind { case brightness, volume }

    var kind: Kind
    var value: Double

    @MainActor
    static func volume(of controller: PlayerController) -> PlayerLevelPill {
        PlayerLevelPill(kind: .volume, value: controller.isMuted ? 0 : controller.volume)
    }

    var systemImage: String {
        switch kind {
        case .brightness: return "sun.max.fill"
        case .volume: return value <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill"
        }
    }
}

struct PlayerLevelPillView: View {
    let pill: PlayerLevelPill

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: pill.systemImage)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 26)
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.24))
                .frame(width: 160, height: 6)
                .overlay(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.white)
                        .frame(width: 160 * min(1, max(0, pill.value)), height: 6)
                }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(height: 48)
        .vesperGlass(in: Capsule(style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(pill.kind == .volume ? "Volume" : "Brightness")
        .accessibilityValue("\(Int((pill.value * 100).rounded())) percent")
    }
}

struct PlayerSeekFlash: Equatable {
    var id = UUID()
    var isForward: Bool
}

struct PlayerSeekFlashView: View {
    let flash: PlayerSeekFlash

    var body: some View {
        Image(systemName: flash.isForward ? "goforward.10" : "gobackward.10")
            .font(.system(size: 44, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 96, height: 96)
            .vesperGlass(in: Circle())
            .accessibilityHidden(true)
    }
}
