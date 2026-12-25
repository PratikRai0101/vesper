import SwiftUI

/// Subtitles, how they look and when they come, and the sound track. Changes
/// show on the running video at once.
struct SubtitleAndAudioPanel: View {
    let controller: PlayerController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = controller.subtitleErrorMessage {
                Text(error)
                    .font(VesperFont.rowSub)
                    .foregroundStyle(VesperTheme.warning)
                    .padding(.bottom, 10)
            }
            PlayerChoiceRow(
                title: "Off",
                isSelected: controller.selectedSubtitleTrackID == nil,
                showsDivider: false
            ) {
                Task { await controller.selectSubtitleTrack(nil) }
            }
            ForEach(controller.embeddedSubtitleTracks) { track in
                subtitleRow(track, source: "In the video")
            }
            ForEach(controller.externalSubtitleTracks) { track in
                subtitleRow(track, source: "From an addon")
            }
            if controller.subtitleTracks.isEmpty {
                note("This stream has no subtitles.")
            }

            heading("Look and timing")
            PlayerSliderRow(
                title: "Size",
                value: "\(Int(controller.subtitleStyle.fontSize))",
                level: styleBinding(\.fontSize),
                range: 14...48,
                step: 1
            )
            PlayerSliderRow(
                title: "Dark background",
                value: "\(Int((controller.subtitleStyle.backgroundOpacity * 100).rounded()))%",
                level: styleBinding(\.backgroundOpacity),
                range: 0...0.95,
                step: 0.05
            )
            HStack {
                Text("Bold")
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                Spacer()
                VesperSwitch(
                    isOn: Binding(
                        get: { controller.subtitleStyle.isBold },
                        set: { controller.subtitleStyle.isBold = $0 }
                    ),
                    accessibilityLabel: "Bold"
                )
            }
            .frame(minHeight: 52)
            timingRow

            heading("Audio")
            if controller.audioTracks.isEmpty {
                note("The sound tracks show up once the video has opened.")
            } else {
                ForEach(Array(controller.audioTracks.enumerated()), id: \.element.id) { index, track in
                    PlayerChoiceRow(
                        title: Self.trackTitle(track),
                        detail: Self.languageName(track.language, besides: Self.trackTitle(track)),
                        isSelected: controller.selectedAudioTrackID == track.id,
                        showsDivider: index > 0
                    ) {
                        controller.selectAudioTrack(track)
                    }
                }
            }
        }
    }

    private func subtitleRow(_ track: PlayerTrack, source: String) -> some View {
        PlayerChoiceRow(
            title: Self.trackTitle(track),
            detail: [Self.languageName(track.language, besides: Self.trackTitle(track)), source]
                .compactMap { $0 }.joined(separator: " · "),
            isSelected: controller.selectedSubtitleTrackID == track.id
        ) {
            Task { await controller.selectSubtitleTrack(track) }
        }
    }

    private var timingRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Timing")
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                Text(Self.timingText(controller.subtitleStyle.delaySeconds))
                    .font(VesperFont.rowSub.monospacedDigit())
                    .foregroundStyle(VesperTheme.textSecondary)
            }
            Spacer(minLength: 8)
            if controller.subtitleStyle.delaySeconds != 0 {
                VesperQuietButton(title: "Reset") { controller.resetSubtitleDelay() }
                    .padding(.trailing, 4)
            }
            VesperRoundIconButton(
                systemImage: "minus", accessibilityLabel: "Subtitles half a second earlier",
                size: 44, fill: .subtle, iconSize: 17, iconWeight: .bold
            ) { controller.adjustSubtitleDelay(by: -SubtitleStyle.delayStep) }
            VesperRoundIconButton(
                systemImage: "plus", accessibilityLabel: "Subtitles half a second later",
                size: 44, fill: .subtle, iconSize: 17, iconWeight: .bold
            ) { controller.adjustSubtitleDelay(by: SubtitleStyle.delayStep) }
        }
        .frame(minHeight: 60)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            .padding(.top, 28)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(VesperTheme.textSecondary)
            .padding(.vertical, 10)
    }

    private func styleBinding(_ path: WritableKeyPath<SubtitleStyle, Double>) -> Binding<Double> {
        Binding(
            get: { controller.subtitleStyle[keyPath: path] },
            set: { controller.subtitleStyle[keyPath: path] = $0 }
        )
    }

    static func timingText(_ delay: Double) -> String {
        guard abs(delay) >= 0.05 else { return "With the sound" }
        return String(format: "%.1f s %@", abs(delay), delay > 0 ? "later" : "earlier")
    }

    /// The track's own name, or its language when the name is only a code
    /// such as "eng".
    static func trackTitle(_ track: PlayerTrack) -> String {
        let name = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty || (2...3).contains(name.count) else { return name }
        let code = name.isEmpty ? track.language : name
        return languageName(code, besides: "") ?? (name.isEmpty ? "Track" : name)
    }

    /// "English" for "en", unless the track name already says so.
    static func languageName(_ code: String?, besides name: String) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty, code.lowercased() != "und" else { return nil }
        let language = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        return name.localizedCaseInsensitiveContains(language) ? nil : language
    }
}
