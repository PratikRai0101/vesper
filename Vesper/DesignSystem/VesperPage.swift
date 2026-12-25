import SwiftUI

/// A page opened from the profile menu: back button in the corner, an
/// optional button across from it, and content that scrolls.
struct VesperPage<Trailing: View, Content: View>: View {
    let onBack: () -> Void
    var topInset: CGFloat = 112
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: (VesperLayoutClass, CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            ZStack(alignment: .top) {
                VesperTheme.pageBackground.ignoresSafeArea()
                ScrollView {
                    content(layout, proxy.size.width)
                        .padding(.top, topInset)
                        .padding(.bottom, 56)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                HStack {
                    VesperRoundIconButton(
                        systemImage: "chevron.left",
                        accessibilityLabel: "Back",
                        size: VesperLayout.backButtonSize,
                        fill: .subtle,
                        iconSize: 19,
                        iconWeight: .semibold,
                        action: onBack
                    )
                    Spacer()
                    trailing
                }
                .padding(.horizontal, layout == .compact ? 16 : 32)
                .padding(.top, 26)
            }
        }
    }
}

extension VesperPage where Trailing == EmptyView {
    init(
        onBack: @escaping () -> Void,
        topInset: CGFloat = 112,
        @ViewBuilder content: @escaping (VesperLayoutClass, CGFloat) -> Content
    ) {
        self.init(onBack: onBack, topInset: topInset, trailing: { EmptyView() }, content: content)
    }
}
