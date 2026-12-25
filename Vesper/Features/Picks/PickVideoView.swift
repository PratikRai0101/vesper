import SwiftUI

/// About one video: why it is here, and more by the same person.
struct PickVideoView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    let video: PickVideo

    @State private var others: [PickVideo]?

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            ZStack(alignment: .topLeading) {
                VesperTheme.canvas.ignoresSafeArea()
                ScrollView {
                    ZStack(alignment: .top) {
                        backdrop(layout: layout, size: proxy.size)
                        content(layout: layout, size: proxy.size)
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)

                VesperBackButton { router.goBack() }
                    .padding(.top, 26)
                    .padding(.leading, layout == .compact ? 16 : 32)
            }
        }
        .ignoresSafeArea(edges: .top)
        .task { others = await container.picks.others(from: video) }
    }

    private func backdrop(layout: VesperLayoutClass, size: CGSize) -> some View {
        let height = layout == .landscape ? size.width * 0.603 - 60 : 860
        return PickArtwork(video: video, isLarge: true)
            .frame(width: size.width, height: height)
            .overlay {
                ZStack {
                    if layout == .landscape {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.72), location: 0),
                                .init(color: .black.opacity(0.45), location: 0.38),
                                .init(color: .clear, location: 0.62)
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )
                        LinearGradient(
                            stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 0.97)],
                            startPoint: .top, endPoint: .bottom
                        )
                    } else {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.4), location: 0),
                                .init(color: .clear, location: 0.24),
                                .init(color: .clear, location: 0.45),
                                .init(color: .black.opacity(0.7), location: 0.78),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                }
            }
    }

    private func content(layout: VesperLayoutClass, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                PickTitle(text: video.title, size: layout == .compact ? 40 : 56)
                Text(video.subline)
                    .font(VesperFont.heroSubline)
                    .foregroundStyle(.white)
                PickButtons(video: video) { notForMe }
                    .padding(.top, 4)
            }
            .frame(maxWidth: layout == .portrait ? 600 : 520, alignment: .leading)
            .frame(
                height: layout == .landscape ? max(380, size.height - 334) : 740,
                alignment: layout == .landscape ? .bottomLeading : .bottomLeading
            )

            Group {
                if layout == .compact {
                    VStack(alignment: .leading, spacing: 36) { why; also(layout) }
                } else {
                    HStack(alignment: .top, spacing: 40) {
                        why.frame(maxWidth: 430, alignment: .leading)
                        Spacer(minLength: 0)
                        also(layout)
                    }
                }
            }
            .padding(.top, layout == .landscape ? 56 : 90)
        }
        .padding(.horizontal, layout.horizontalMargin)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var notForMe: some View {
        VesperGlassPillButton(title: "Not for me") {
            container.picks.notForMe(video)
            router.goBack()
        }
    }

    private var why: some View {
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Why this is here")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(PicksWords.reasons(for: video, state: container.picks.state, now: Date()), id: \.self) { reason in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(VesperTheme.accent)
                            .accessibilityHidden(true)
                        Text(reason)
                            .font(VesperFont.footnote)
                            .foregroundStyle(Color.white.opacity(0.94))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func also(_ layout: VesperLayoutClass) -> some View {
        let width: CGFloat = layout == .landscape ? 250 : 178
        if others?.isEmpty != true {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Also from \(video.channelName)")
                HStack(alignment: .top, spacing: 18) {
                    if let others {
                        ForEach(others) { PickCard(video: $0, width: width, showsChannel: false) }
                    } else {
                        ForEach(0..<2, id: \.self) { _ in
                            VesperLoadingPlaceholder(width: width, height: width * 9 / 16, cornerRadius: VesperRadius.card)
                        }
                    }
                }
            }
            .frame(width: width * 2 + 18, alignment: .leading)
        }
    }
}
