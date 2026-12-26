import SwiftUI

/// E-Load / P-Load skeleton: hero block, two subject lines, three pill
/// buttons, the Three for tonight heading and three card placeholders.
struct HomeLoadingView: View {
    let size: CGSize
    let layout: VesperLayoutClass

    private var margin: CGFloat { layout.horizontalMargin }
    private var width: CGFloat { size.width }
    private var heroTop: CGFloat {
        switch layout {
        case .portrait: 400
        case .landscape: min(536, layout.heroHeightAboveThreeRow(in: size)) - 236
        default: 300
        }
    }
    private var headingGap: CGFloat { layout == .portrait ? 40 : 36 }
    private var cardGap: CGFloat { layout == .portrait ? 17 : 21 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Spacer().frame(height: heroTop)

                VStack(alignment: .leading, spacing: 0) {
                    VesperLoadingPlaceholder(
                        width: min(420, width - margin * 2),
                        height: 84,
                        cornerRadius: 18
                    )
                    Spacer().frame(height: 22)
                    VesperLoadingPlaceholder(width: 220, height: 18, cornerRadius: 9)
                    Spacer().frame(height: 16)
                    VesperLoadingPlaceholder(width: 340, height: 18, cornerRadius: 9)
                    Spacer().frame(height: 24)
                    HStack(spacing: 12) {
                        VesperLoadingPlaceholder(width: 157, height: 54, cornerRadius: 27)
                        VesperLoadingPlaceholder(width: 54, height: 54, cornerRadius: 27)
                        VesperLoadingPlaceholder(width: 54, height: 54, cornerRadius: 27)
                    }
                }
                .padding(.horizontal, margin)

                Spacer().frame(height: headingGap)

                Text("Three for tonight")
                    .font(VesperFont.sectionTitle)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .padding(.horizontal, margin)

                Spacer().frame(height: 14)

                if layout == .compact {
                    compactCards
                } else {
                    regularCards
                }

                Spacer().frame(height: 40)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Home")
    }

    private var regularCards: some View {
        let available = max(0, width - margin * 2 - cardGap * 2)
        let cardWidth = available / 3
        return HStack(alignment: .top, spacing: cardGap) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    VesperLoadingPlaceholder(
                        width: cardWidth,
                        height: cardWidth / VesperTheme.backdropAspectRatio,
                        cornerRadius: 14
                    )
                    Spacer().frame(height: 6)
                    VesperLoadingPlaceholder(width: 90, height: 14, cornerRadius: 7)
                    Spacer().frame(height: 0)
                    VesperLoadingPlaceholder(width: 170, height: 16, cornerRadius: 8)
                }
            }
        }
        .padding(.horizontal, margin)
    }

    private var compactCards: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    VesperLoadingPlaceholder(height: 150, cornerRadius: 14)
                    VesperLoadingPlaceholder(width: 90, height: 14, cornerRadius: 7)
                    VesperLoadingPlaceholder(width: 170, height: 16, cornerRadius: 8)
                }
            }
        }
        .padding(.horizontal, margin)
    }
}

#Preview("Home loading") {
    ZStack(alignment: .top) {
        VesperTheme.pageBackground.ignoresSafeArea()
        HomeLoadingView(size: CGSize(width: 1194, height: 834), layout: .landscape)
    }
    .frame(width: 1194, height: 834)
}
