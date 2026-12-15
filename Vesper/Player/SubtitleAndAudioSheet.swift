import SwiftUI

/// Audio track picker, embedded + Stremio Addon subtitle picker, timing offset,
/// and subtitle styling controls.
struct SubtitleAndAudioSheet: View {
    let controller: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    audioSection
                    subtitleSection
                    styleSection
                }
                .padding(24)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Subtitles & Audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Audio

    private var audioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Audio")
            if controller.audioTracks.isEmpty {
                emptyRow("No embedded audio tracks reported yet.")
            } else {
                ForEach(controller.audioTracks) { track in
                    trackRow(
                        track: track,
                        isSelected: controller.selectedAudioTrackID == track.id
                    ) {
                        controller.selectAudioTrack(track)
                    }
                }
            }
        }
    }

    // MARK: - Subtitles

    private var subtitleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Subtitles")
            if let error = controller.subtitleErrorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            trackRow(
                title: "Off",
                subtitle: nil,
                isSelected: controller.selectedSubtitleTrackID == nil
            ) {
                Task { await controller.selectSubtitleTrack(nil) }
            }

            if !controller.embeddedSubtitleTracks.isEmpty {
                Text("Embedded")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 4)
                ForEach(controller.embeddedSubtitleTracks) { track in
                    trackRow(
                        track: track,
                        isSelected: controller.selectedSubtitleTrackID == track.id
                    ) {
                        Task { await controller.selectSubtitleTrack(track) }
                    }
                }
            }

            if !controller.externalSubtitleTracks.isEmpty {
                Text("Streaming Addons")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.top, 4)
                ForEach(controller.externalSubtitleTracks) { track in
                    trackRow(
                        track: track,
                        isSelected: controller.selectedSubtitleTrackID == track.id
                    ) {
                        Task { await controller.selectSubtitleTrack(track) }
                    }
                }
            }

            if controller.embeddedSubtitleTracks.isEmpty && controller.externalSubtitleTracks.isEmpty {
                emptyRow("No subtitle tracks found for this Stream.")
            }
        }
    }

    // MARK: - Style

    private var styleSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeader("Timing & Style")

            HStack(spacing: 12) {
                Text("Offset")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Button("-0.5s") { controller.adjustSubtitleDelay(by: -0.5) }
                    .buttonStyle(OffsetButtonStyle())
                Text(String(format: "%+.1fs", controller.subtitleStyle.delaySeconds))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 58)
                Button("+0.5s") { controller.adjustSubtitleDelay(by: 0.5) }
                    .buttonStyle(OffsetButtonStyle())
                Button("Reset") { controller.resetSubtitleDelay() }
                    .buttonStyle(OffsetButtonStyle())
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Font Size")
                    Spacer()
                    Text("\(Int(controller.subtitleStyle.fontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7))
                }
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))

                Slider(
                    value: Binding(
                        get: { controller.subtitleStyle.fontSize },
                        set: { controller.subtitleStyle.fontSize = $0 }
                    ),
                    in: 14...48,
                    step: 1
                )
                .tint(.white)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Background")
                    Spacer()
                    Text("\(Int((controller.subtitleStyle.backgroundOpacity * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.7))
                }
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))

                Slider(
                    value: Binding(
                        get: { controller.subtitleStyle.backgroundOpacity },
                        set: { controller.subtitleStyle.backgroundOpacity = $0 }
                    ),
                    in: 0...0.95,
                    step: 0.05
                )
                .tint(.white)
            }

            Toggle(
                "Bold Text",
                isOn: Binding(
                    get: { controller.subtitleStyle.isBold },
                    set: { controller.subtitleStyle.isBold = $0 }
                )
            )
            .font(.subheadline)
            .tint(.white)
        }
    }

    // MARK: - Building blocks

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.white)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.55))
            .padding(.vertical, 4)
    }

    private func trackRow(track: PlayerTrack, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let subtitle = [track.language, track.isEmbedded ? "Embedded" : "External"]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return trackRow(
            title: track.name,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            isSelected: isSelected,
            action: action
        )
    }

    private func trackRow(
        title: String,
        subtitle: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.06))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct OffsetButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.24 : 0.12))
            )
    }
}
