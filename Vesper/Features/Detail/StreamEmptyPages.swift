import SwiftUI

/// Dimmed full-bleed Title artwork behind the two Stream empty states.
struct StreamMessageBackdrop: View {
    let title: Title
    var backdropURL: URL? = nil
    var posterURL: URL? = nil

    var body: some View {
        ZStack {
            Color.black
            let resolvedBackdrop = backdropURL
                ?? TMDBImageURL.backdrop(title.backdropPath, size: "w1280")
                ?? posterURL
                ?? TMDBImageURL.poster(title.posterPath, size: "w780")
            if let url = resolvedBackdrop {
                GeometryReader { proxy in
                    VesperCachedImage(url: url) {
                        Color.clear
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }
                .brightness(-0.58)
                .saturation(0.82)
            }
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.60), location: 0.0),
                    .init(color: .clear, location: 0.70)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.40),
                    .init(color: .black.opacity(0.80), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

/// E-None / P-None: "No streams for X yet", which Addons had nothing and
/// which did not answer, "Ask again", "Sources", and three playable Titles.
struct NoStreamsEmptyPage: View {
    let title: Title
    let statuses: [StreamSourceStatus]
    let hasSources: Bool
    let suggestions: StreamSuggestionsLoader
    let onBack: () -> Void
    let onAskAgain: () -> Void
    let onSources: () -> Void
    let onOpenTitle: (Title) -> Void

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let horizontal: CGFloat = layout == .landscape ? 72 : (layout == .portrait ? 56 : 24)
            let top: CGFloat = layout == .landscape ? 150 : (layout == .portrait ? 440 : 104)
            let textWidth: CGFloat = min(
                layout == .landscape ? 600 : (layout == .portrait ? 620 : 520),
                max(0, proxy.size.width - horizontal * 2)
            )
            let sectionGap: CGFloat = layout == .landscape ? 130 : (layout == .portrait ? 218 : 44)

            ZStack(alignment: .topLeading) {
                StreamMessageBackdrop(title: title)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(StreamEmptyCopy.noStreamsTitle(title: title))
                                .font(.system(size: layout == .compact ? 40 : 52, weight: .heavy))
                                .tracking(layout == .compact ? -1.2 : -1.56)
                                .lineSpacing(-2)
                                .foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(StreamEmptyCopy.emptyMessage(statuses: statuses, hasSources: hasSources))
                                .font(.system(size: layout == .compact ? 17 : 19))
                                .lineSpacing(5)
                                .foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 18)
                            HStack(spacing: 12) {
                                Button("Ask again", action: onAskAgain)
                                    .buttonStyle(VesperWhitePillButtonStyle())
                                Button("Sources", action: onSources)
                                    .buttonStyle(VesperGlassPillButtonStyle())
                            }
                            .padding(.top, 30)
                        }
                        .frame(maxWidth: textWidth, alignment: .leading)

                        if !suggestions.items.isEmpty {
                            playableNowSection(layout: layout, proxy: proxy, sectionGap: sectionGap)
                        }
                        Color.clear.frame(height: 40)
                    }
                    .padding(.leading, horizontal)
                    .padding(.trailing, horizontal)
                    .padding(.top, top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)

                VesperRoundIconButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: "Back",
                    size: VesperLayout.backButtonSize,
                    fill: .glass,
                    iconSize: 19,
                    iconWeight: .semibold,
                    action: onBack
                )
                .padding(.top, 26)
                .padding(.leading, 32)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private func playableNowSection(
        layout: VesperLayoutClass,
        proxy: GeometryProxy,
        sectionGap: CGFloat
    ) -> some View {
        let cardWidth: CGFloat = layout == .landscape ? 336 : (layout == .portrait ? 240 : 224)
        let cardHeight: CGFloat = layout == .landscape ? 158 : 135
        let spacing: CGFloat = layout == .landscape ? 21 : (layout == .portrait ? 17 : 16)

        VStack(alignment: .leading, spacing: 14) {
            Text(VesperThree.heading("Three you can play now", count: suggestions.items.count))
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.22)
                .foregroundStyle(.white)
                .padding(.bottom, 0)

            if layout == .compact {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: spacing) {
                        cards(cardWidth: cardWidth, cardHeight: cardHeight)
                    }
                }
                .scrollClipDisabled()
                .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: spacing) {
                    cards(cardWidth: cardWidth, cardHeight: cardHeight)
                }
            }
        }
        .padding(.top, sectionGap)
    }

    @ViewBuilder
    private func cards(cardWidth: CGFloat, cardHeight: CGFloat) -> some View {
        ForEach(suggestions.items) { item in
            Button {
                onOpenTitle(item.title)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack {
                        VesperTheme.surfaceElevated
                        let url = TMDBImageURL.backdrop(item.title.backdropPath, size: "w780")
                            ?? TMDBImageURL.poster(item.title.posterPath, size: "w780")
                        if let url {
                            VesperCachedImage(url: url) { Color.clear }
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Text(item.eyebrow)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .padding(.top, 12)
                    Text(item.title.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 3)
                }
                .frame(width: cardWidth, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.eyebrow), \(item.title.name)")
        }
    }
}

/// E-VPN / P-VPN: every Stream is a torrent and the VPN-only rule blocks it.
/// Carries on by itself once the VPN is on.
struct VPNRequiredEmptyPage: View {
    let title: Title
    let onBack: () -> Void
    let onCheckAgain: () -> Void
    let onChangeRule: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let horizontal: CGFloat = layout == .landscape ? 72 : (layout == .portrait ? 56 : 24)
            let top: CGFloat = layout == .landscape ? 270 : (layout == .portrait ? 470 : 140)
            let textWidth: CGFloat = min(
                layout == .landscape ? 600 : (layout == .portrait ? 620 : 520),
                max(0, proxy.size.width - horizontal * 2)
            )

            ZStack(alignment: .topLeading) {
                StreamMessageBackdrop(title: title)

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(StreamEmptyCopy.vpnTitle())
                            .font(.system(size: layout == .compact ? 40 : 52, weight: .heavy))
                            .tracking(layout == .compact ? -1.2 : -1.56)
                            .lineSpacing(-2)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(StreamEmptyCopy.vpnMessage(title: title))
                            .font(.system(size: layout == .compact ? 17 : 19))
                            .lineSpacing(5)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 18)
                        HStack(spacing: 12) {
                            Button("Check again", action: onCheckAgain)
                                .buttonStyle(VesperWhitePillButtonStyle())
                            Button("Change this rule", action: onChangeRule)
                                .buttonStyle(VesperGlassPillButtonStyle())
                        }
                        .padding(.top, 30)
                        Text(StreamEmptyCopy.vpnFootnote())
                            .font(.system(size: 16))
                            .lineSpacing(4)
                            .foregroundStyle(.white.opacity(0.80))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 20)
                    }
                    .frame(maxWidth: textWidth, alignment: .leading)
                    .padding(.leading, horizontal)
                    .padding(.trailing, horizontal)
                    .padding(.top, top)
                    .padding(.bottom, 40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)

                VesperRoundIconButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: "Back",
                    size: VesperLayout.backButtonSize,
                    fill: .glass,
                    iconSize: 19,
                    iconWeight: .semibold,
                    action: onBack
                )
                .padding(.top, 26)
                .padding(.leading, 32)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
    }
}
