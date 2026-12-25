import SwiftUI

/// Skeleton shape from the E-Load / P-Load boards: a rounded block in white
/// 9% used while data streams in.
struct VesperLoadingPlaceholder: View {
    var width: CGFloat? = nil
    var height: CGFloat
    var cornerRadius: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(VesperTheme.placeholderFill)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .accessibilityHidden(true)
    }
}

#Preview("Loading placeholder") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 14) {
            VesperLoadingPlaceholder(width: 420, height: 84, cornerRadius: 18)
            VesperLoadingPlaceholder(width: 220, height: 18, cornerRadius: 9)
            VesperLoadingPlaceholder(width: 340, height: 18, cornerRadius: 9)
            HStack(spacing: 12) {
                VesperLoadingPlaceholder(width: 157, height: 54, cornerRadius: 27)
                VesperLoadingPlaceholder(width: 54, height: 54, cornerRadius: 27)
                VesperLoadingPlaceholder(width: 54, height: 54, cornerRadius: 27)
            }
        }
        .padding(36)
    }
}
