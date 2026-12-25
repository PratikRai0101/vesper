import SwiftUI

struct VesperMessageAction {
    let title: String
    var systemImage: String? = nil
    var isPrimary: Bool = true
    let action: () -> Void
}

struct VesperMessageProgress {
    let value: Double
    let leadingLabel: String
    let trailingLabel: String
}

/// Full-bleed message page from the E-Stream and E-VPN boards: dimmed artwork,
/// a 48 pt back/close button top-left, 52 pt headline, one paragraph, up to two
/// pill actions, a footnote and an optional playback progress bar at the bottom.
struct VesperMessagePage: View {
    let backgroundURL: URL?
    let title: String
    let message: String
    var primaryAction: VesperMessageAction? = nil
    var secondaryAction: VesperMessageAction? = nil
    var footnote: String? = nil
    var progress: VesperMessageProgress? = nil
    var dismissIcon: String = "chevron.left"
    var dismissLabel: String = "Back"
    let onDismiss: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin: CGFloat = layout == .compact ? VesperLayout.compactMargin : 72
            let titleSize: CGFloat = layout == .compact ? 40 : 52

            ZStack {
                background
                VesperTheme.scrim.ignoresSafeArea()

                VStack(alignment: .leading, spacing: 0) {
                    VesperRoundIconButton(
                        systemImage: dismissIcon,
                        accessibilityLabel: dismissLabel,
                        size: VesperLayout.backButtonSize,
                        fill: .glass,
                        iconSize: dismissIcon == "xmark" ? 17 : 19,
                        iconWeight: dismissIcon == "xmark" ? .bold : .semibold,
                        action: onDismiss
                    )
                    .padding(.leading, 32)
                    .padding(.top, 26)
                    Spacer(minLength: 0)
                    content(
                        layout: layout,
                        margin: margin,
                        titleSize: titleSize,
                        width: min(600, proxy.size.width - margin * 2)
                    )
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let progress {
                    VStack(spacing: 0) {
                        Spacer()
                        progressFooter(progress, layout: layout)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
    }

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let backgroundURL {
                GeometryReader { proxy in
                    VesperCachedImage(url: backgroundURL) {
                        Color.clear
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }
                .saturation(0.7)
                .brightness(-0.06)
            }
            LinearGradient(
                colors: [.black.opacity(0.64), .black.opacity(0.34), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            LinearGradient(
                colors: [.clear, .black.opacity(0.58)],
                startPoint: .center,
                endPoint: .bottom
            )
        }
    }

    private func content(
        layout: VesperLayoutClass,
        margin: CGFloat,
        titleSize: CGFloat,
        width: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: titleSize, weight: .heavy))
                .tracking(-1.56)
                .lineSpacing(-2)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(message)
                .font(.system(size: layout == .compact ? 17 : 19))
                .lineSpacing(5)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)

            if primaryAction != nil || secondaryAction != nil {
                HStack(spacing: 12) {
                    if let primaryAction {
                        if primaryAction.isPrimary {
                            VesperPrimaryPillButton(
                                title: primaryAction.title,
                                systemImage: primaryAction.systemImage,
                                action: primaryAction.action
                            )
                        } else {
                            VesperGlassPillButton(
                                title: primaryAction.title,
                                systemImage: primaryAction.systemImage,
                                action: primaryAction.action
                            )
                        }
                    }
                    if let secondaryAction {
                        if secondaryAction.isPrimary {
                            VesperPrimaryPillButton(
                                title: secondaryAction.title,
                                systemImage: secondaryAction.systemImage,
                                action: secondaryAction.action
                            )
                        } else {
                            VesperGlassPillButton(
                                title: secondaryAction.title,
                                systemImage: secondaryAction.systemImage,
                                action: secondaryAction.action
                            )
                        }
                    }
                }
                .padding(.top, 32)
            }

            if let footnote, !footnote.isEmpty {
                Text(footnote)
                    .font(.system(size: 16))
                    .lineSpacing(4)
                    .foregroundStyle(VesperTheme.onDarkBody)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.leading, margin)
        .padding(.vertical, 24)
    }

    private func progressFooter(_ progress: VesperMessageProgress, layout: VesperLayoutClass) -> some View {
        VStack(spacing: 11) {
            VesperProgressBar(
                value: progress.value,
                tint: .white,
                height: 8
            )
            HStack {
                Text(progress.leadingLabel)
                Spacer()
                Text(progress.trailingLabel)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
        }
        .padding(.horizontal, layout == .compact ? 24 : 40)
        .padding(.bottom, 36)
        .opacity(0.7)
    }
}

#Preview("Message page") {
    VesperMessagePage(
        backgroundURL: nil,
        title: "This stream stopped",
        message: "Its source took too long to answer. You were 2:47 in, and that’s where you’ll carry on.",
        primaryAction: VesperMessageAction(title: "Try the next one", systemImage: "play.fill", action: {}),
        secondaryAction: VesperMessageAction(title: "Choose a stream", isPrimary: false, action: {}),
        footnote: "Next one: 1080p, direct, 96 MB",
        progress: VesperMessageProgress(value: 0.36, leadingLabel: "2:47", trailingLabel: "−4:57"),
        onDismiss: {}
    )
    .frame(width: 1194, height: 834)
}
