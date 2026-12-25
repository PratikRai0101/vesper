import SwiftUI

/// Glass panel over the running video: on the right on a wide screen, at the
/// bottom on an upright one, so the picture stays in sight.
struct PlayerPanelView<Content: View>: View {
    let title: String
    let metrics: PlayerMetrics
    let size: CGSize
    let onClose: () -> Void
    @ViewBuilder let content: Content

    static func width(metrics: PlayerMetrics, size: CGSize) -> CGFloat {
        metrics.layout == .landscape ? 420 : max(0, size.width - inset(metrics) * 2)
    }

    static func inset(_ metrics: PlayerMetrics) -> CGFloat {
        metrics.layout.isCompact ? 10 : 20
    }

    private var height: CGFloat {
        let available = max(0, size.height - Self.inset(metrics) * 2)
        return metrics.layout == .landscape || metrics.isShort ? available : available * 0.56
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(VesperFont.dialogTitle)
                    .tracking(-0.5)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                VesperCloseButton(action: onClose)
            }
            .padding(.top, 22)
            .padding(.bottom, 14)
            .padding(.horizontal, 26)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .frame(width: Self.width(metrics: metrics, size: size), height: height, alignment: .top)
        .background {
            let shape = RoundedRectangle(cornerRadius: VesperRadius.sheet, style: .continuous)
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(VesperTheme.panel.opacity(0.82))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: VesperRadius.sheet, style: .continuous))
        .padding(Self.inset(metrics))
        .frame(
            width: size.width,
            height: size.height,
            alignment: metrics.layout == .landscape ? .trailing : .bottom
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// Row with a check on the right for the chosen track or Stream.
struct PlayerChoiceRow: View {
    let title: String
    var detail: String? = nil
    var trailing: String? = nil
    let isSelected: Bool
    var isBusy = false
    var isEnabled = true
    var showsDivider = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(VesperFont.rowSub)
                            .foregroundStyle(VesperTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 15).monospacedDigit())
                        .foregroundStyle(VesperTheme.textSecondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                if isBusy {
                    ProgressView().controlSize(.small).tint(.white).frame(width: 20)
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(VesperTheme.accent)
                        .opacity(isSelected ? 1 : 0)
                        .frame(width: 20)
                }
            }
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .overlay(alignment: .top) {
            if showsDivider {
                Rectangle().fill(VesperTheme.divider).frame(height: 1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Slider row used for sound and the look of subtitles.
struct PlayerSliderRow: View {
    let title: String
    let value: String
    @Binding var level: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).foregroundStyle(.white)
                Spacer()
                Text(value).foregroundStyle(VesperTheme.textSecondary).monospacedDigit()
            }
            .font(.system(size: 16))
            .accessibilityHidden(true)
            Slider(value: $level, in: range, step: step)
                .tint(.white)
                .accessibilityLabel(title)
                .accessibilityValue(value)
        }
        .padding(.vertical, 8)
    }
}
