import SwiftUI

// MARK: - Filter chip

/// Pill filter chip from the stream picker and Library boards.
/// Selected is white with black text; unselected is white 10% with white text.
struct VesperFilterChip: View {
    let title: String
    var count: Int? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(VesperFont.chip)
                if let count {
                    Text("\(count)")
                        .font(VesperFont.chip.monospacedDigit())
                        .opacity(0.7)
                }
            }
            .foregroundStyle(isSelected ? Color.black : Color.white)
            .padding(.horizontal, 18)
            .frame(minHeight: VesperLayout.chipHeight)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? Color.white : VesperTheme.chipFill)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }
}

// MARK: - Dropdown chip

/// Chip that opens a menu of choices (e.g. Any status, All genres).
struct VesperDropdownChip: View {
    let title: String
    var isSelected: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(VesperFont.chip)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .frame(minHeight: VesperLayout.chipHeight)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? VesperTheme.accent.opacity(0.22) : VesperTheme.chipFill)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSelected ? VesperTheme.accent.opacity(0.6) : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Opens choices")
    }
}

#Preview("Chips") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                VesperFilterChip(title: "All", isSelected: true) {}
                VesperFilterChip(title: "4K", isSelected: false) {}
                VesperFilterChip(title: "1080p", isSelected: false) {}
                VesperFilterChip(title: "Direct", isSelected: false) {}
            }
            HStack(spacing: 8) {
                VesperDropdownChip(title: "Any status") {}
                VesperDropdownChip(title: "All genres") {}
                VesperDropdownChip(title: "Recently added", isSelected: true) {}
            }
        }
        .padding(24)
    }
}
