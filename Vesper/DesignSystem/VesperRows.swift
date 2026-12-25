import SwiftUI

// MARK: - Switch

/// Board switch: 56 x 34 track with a 28 pt white thumb, within a 60 x 44 tap target.
struct VesperSwitch: View {
    @Binding var isOn: Bool
    let accessibilityLabel: String

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? VesperTheme.accent : Color.white.opacity(0.20))
                Circle()
                    .fill(Color.white)
                    .frame(
                        width: VesperLayout.toggleThumb,
                        height: VesperLayout.toggleThumb
                    )
            }
            .padding(3)
            .frame(
                width: VesperLayout.toggleWidth,
                height: VesperLayout.toggleHeight
            )
            .frame(
                width: VesperLayout.toggleTapWidth,
                height: VesperLayout.minTapTarget
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - List rows

enum VesperRowAccessory {
    case none
    case value(String)
    case chevron
    case valueChevron(String)
    case toggle(Binding<Bool>)
}

/// List row from the Settings, Sources and account boards: 18 pt semibold
/// title, optional 15 pt sub line, and a value, chevron or switch.
struct VesperListRow: View {
    let title: String
    var subtitle: String? = nil
    var accessory: VesperRowAccessory = .none
    var showsDivider: Bool = true
    var minHeight: CGFloat = 74
    var titleFont: Font = VesperFont.listTitle
    var action: (() -> Void)? = nil

    var body: some View {
        Group {
            if let action, !isToggle {
                Button(action: action) {
                    rowContent
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            } else {
                rowContent
            }
        }
    }

    private var isToggle: Bool {
        if case .toggle = accessory { return true }
        return false
    }

    private var rowContent: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(VesperFont.listSub)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            accessoryView
        }
        .padding(.vertical, 12)
        .frame(minHeight: minHeight)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if showsDivider {
                Rectangle()
                    .fill(VesperTheme.divider)
                    .frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var accessoryView: some View {
        switch accessory {
        case .none:
            EmptyView()
        case .value(let value):
            Text(value)
                .font(.system(size: 15))
                .foregroundStyle(VesperTheme.textSecondary)
                .lineLimit(1)
        case .chevron:
            Image(systemName: "chevron.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.56))
        case .valueChevron(let value):
            HStack(spacing: 8) {
                Text(value)
                    .font(.system(size: 15))
                    .foregroundStyle(VesperTheme.textSecondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        case .toggle(let binding):
            VesperSwitch(isOn: binding, accessibilityLabel: title)
        }
    }
}

/// Convenience wrapper for a row with a switch.
struct VesperToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var showsDivider: Bool = true

    var body: some View {
        VesperListRow(
            title: title,
            subtitle: subtitle,
            accessory: .toggle($isOn),
            showsDivider: showsDivider
        )
    }
}

#Preview("List rows") {
    @Previewable @State var enabled = true
    @Previewable @State var wifiOnly = false

    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 0) {
            VesperToggleRow(
                title: "Next episode",
                subtitle: "Offered as the credits start.",
                isOn: $enabled,
                showsDivider: false
            )
            VesperToggleRow(
                title: "Wi-Fi only",
                subtitle: "Only download over Wi-Fi.",
                isOn: $wifiOnly
            )
            VesperListRow(
                title: "Audio",
                accessory: .value("Original")
            )
            VesperListRow(
                title: "Sources",
                accessory: .valueChevron("6 on"),
                action: {}
            )
            VesperListRow(
                title: "Profiles",
                accessory: .chevron,
                action: {}
            )
        }
        .padding(.horizontal, 32)
    }
}
