import SwiftUI

/// Section heading from the boards: 22 pt bold with tighter tracking.
/// A heading with an arrow is a 44 pt tap target that opens the full list.
struct VesperSectionHeading: View {
    let title: String
    var showsArrow: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) {
                label
                    .frame(minHeight: VesperLayout.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityHint("Opens all")
        } else {
            label
        }
    }

    private var label: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(VesperFont.sectionTitle)
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(1)
            if showsArrow {
                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }
}

#Preview("Section headings") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Continue Watching")
            VesperSectionHeading(title: "More like this", showsArrow: true) {}
            VesperSectionHeading(title: "Free from Blender Studio", showsArrow: true) {}
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}
