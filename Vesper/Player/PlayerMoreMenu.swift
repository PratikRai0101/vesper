import SwiftUI

/// The "…" menu: speed, sound, how the picture fits, and one line about the
/// connection.
struct PlayerMoreMenu: View {
    let controller: PlayerController

    static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Speed") {
                HStack(spacing: 4) {
                    ForEach(Self.speeds, id: \.self) { speed in
                        choice(
                            PlayerText.speed(speed),
                            isSelected: abs(controller.playbackRate - speed) < 0.001
                        ) { controller.setPlaybackSpeed(speed) }
                    }
                }
            }
            section("Sound") {
                HStack(spacing: 12) {
                    Button {
                        controller.toggleMute()
                    } label: {
                        Image(systemName: isSilent ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(controller.isMuted ? "Sound on" : "Mute")
                    Slider(value: Binding(
                        get: { controller.isMuted ? 0 : controller.volume },
                        set: {
                            if controller.isMuted, $0 > 0 { controller.setMuted(false) }
                            controller.setVolume($0)
                        }
                    ), in: 0...1)
                    .tint(.white)
                    .accessibilityLabel("Volume")
                }
            }
            section("Picture") {
                HStack(spacing: 4) {
                    choice("Whole picture", isSelected: controller.aspectMode == .fit) {
                        controller.setAspectMode(.fit)
                    }
                    choice("Fill the screen", isSelected: controller.aspectMode == .fill) {
                        controller.setAspectMode(.fill)
                    }
                }
            }
            Text(PlayerText.connection(
                isTorrent: controller.currentStream.stream.isTorrent,
                isLocal: controller.currentStream.isLocalDownload,
                stats: controller.torrentStats,
                cachedAhead: controller.cachedAheadSeconds
            ))
            .font(VesperFont.rowSub.monospacedDigit())
            .foregroundStyle(VesperTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(maxWidth: 380)
        .background {
            let shape = RoundedRectangle(cornerRadius: VesperRadius.menu, style: .continuous)
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(VesperTheme.accountMenuFill.opacity(0.86))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: VesperRadius.menu, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var isSilent: Bool { controller.isMuted || controller.volume <= 0.001 }

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VesperTheme.textSecondary)
            content()
        }
    }

    private func choice(
        _ title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(isSelected ? Color.black : Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? Color.white : Color.white.opacity(0.10))
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
