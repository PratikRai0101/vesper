import SwiftUI

// MARK: - Pill buttons

/// White primary pill from the boards: 54 pt high, 27 pt radius, 18 pt bold.
struct VesperWhitePillButtonStyle: ButtonStyle {
    var trailingPadding: CGFloat = 30
    var leadingPadding: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VesperFont.primaryButton)
            .foregroundStyle(.black)
            .padding(.leading, leadingPadding ?? trailingPadding)
            .padding(.trailing, trailingPadding)
            .frame(minHeight: VesperLayout.primaryButtonHeight)
            .background(Capsule(style: .continuous).fill(Color.white))
            .contentShape(Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.84 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Glass pill from the boards: 54 pt high, 27 pt radius, 17 pt bold.
struct VesperGlassPillButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VesperFont.glassButton)
            .foregroundStyle(.white)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: VesperLayout.glassButtonHeight)
            .vesperGlass(in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// White primary pill with an optional leading icon (e.g. Resume, Play).
struct VesperPrimaryPillButton: View {
    let title: String
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 21, weight: .bold))
                }
                Text(title)
            }
        }
        .buttonStyle(
            VesperWhitePillButtonStyle(
                trailingPadding: 30,
                leadingPadding: systemImage == nil ? 30 : 26
            )
        )
        .accessibilityLabel(title)
    }
}

/// Glass pill with an optional leading icon (e.g. Choose a stream).
struct VesperGlassPillButton: View {
    let title: String
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .bold))
                }
                Text(title)
            }
        }
        .buttonStyle(VesperGlassPillButtonStyle())
        .accessibilityLabel(title)
    }
}

// MARK: - Round icon buttons

enum VesperRoundIconButtonFill {
    /// Dark translucent glass used over artwork (hero +, info, back).
    case glass
    /// Light translucent fill used inside sheets and cards.
    case subtle
    /// Accent fill with dark glyph.
    case accent

    @ViewBuilder
    func background(_ circle: Circle) -> some View {
        switch self {
        case .glass:
            VesperGlassBackground(shape: circle)
        case .subtle:
            circle.fill(Color.white.opacity(0.12))
        case .accent:
            circle.fill(VesperTheme.accent)
        }
    }

    var foreground: Color {
        switch self {
        case .glass, .subtle: return .white
        case .accent: return VesperTheme.accentForeground
        }
    }
}

/// Round icon button: 54 pt by default (hero controls), or 48 pt for back and
/// close controls. Every button is at least a 44 pt tap target.
struct VesperRoundIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var size: CGFloat = VesperLayout.iconButtonSize
    var fill: VesperRoundIconButtonFill = .glass
    var iconSize: CGFloat? = nil
    var iconWeight: Font.Weight = .medium
    /// Colours the glyph while the button is on, like a filled heart.
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize ?? size * 0.42, weight: iconWeight))
                .foregroundStyle(tint ?? fill.foreground)
                .frame(width: size, height: size)
                .background { fill.background(Circle()) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(minWidth: VesperLayout.minTapTarget, minHeight: VesperLayout.minTapTarget)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 48 pt glass back button that replaces the top bar on Title and settings pages.
struct VesperBackButton: View {
    var accessibilityLabel: String = "Back"
    let action: () -> Void

    var body: some View {
        VesperRoundIconButton(
            systemImage: "chevron.left",
            accessibilityLabel: accessibilityLabel,
            size: VesperLayout.backButtonSize,
            fill: .glass,
            iconSize: 19,
            iconWeight: .semibold,
            action: action
        )
    }
}

/// 48 pt close button used in sheet cards.
struct VesperCloseButton: View {
    var accessibilityLabel: String = "Close"
    let action: () -> Void

    var body: some View {
        VesperRoundIconButton(
            systemImage: "xmark",
            accessibilityLabel: accessibilityLabel,
            size: VesperLayout.backButtonSize,
            fill: .subtle,
            iconSize: 17,
            iconWeight: .bold,
            action: action
        )
    }
}

// MARK: - Quiet text button

/// Borderless text button with a 44 pt tap target (e.g. Show three others).
struct VesperQuietButton: View {
    let title: String
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(VesperFont.quietButton)
                .foregroundStyle(tint)
                .frame(minHeight: VesperLayout.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

#Preview("Pill buttons") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                VesperPrimaryPillButton(title: "Resume", systemImage: "play.fill") {}
                VesperRoundIconButton(
                    systemImage: "plus",
                    accessibilityLabel: "Add to Library"
                ) {}
                VesperRoundIconButton(
                    systemImage: "info.circle",
                    accessibilityLabel: "Details"
                ) {}
            }
            HStack(spacing: 12) {
                VesperGlassPillButton(title: "Choose a stream") {}
                VesperGlassPillButton(title: "Try the next one", systemImage: "play.fill") {}
            }
            HStack(spacing: 12) {
                VesperBackButton {}
                VesperCloseButton {}
                VesperQuietButton(title: "Show three others") {}
            }
        }
        .padding(24)
    }
}
