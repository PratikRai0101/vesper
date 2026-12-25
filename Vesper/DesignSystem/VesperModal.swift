import SwiftUI

extension View {
    /// Shows a card centred over a dimmed page, the way every dialog and
    /// step on the boards appears. The card scrolls when the keyboard or a
    /// narrow window leaves too little room.
    func vesperModal<Card: View>(
        isPresented: Bool,
        onDismiss: @escaping () -> Void,
        @ViewBuilder card: @escaping () -> Card
    ) -> some View {
        overlay {
            if isPresented {
                GeometryReader { proxy in
                    ScrollView {
                        card()
                            .padding(24)
                            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                            .background {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .onTapGesture(perform: onDismiss)
                            }
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                }
                .background(VesperTheme.scrim.ignoresSafeArea())
                .accessibilityAddTraits(.isModal)
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .animation(.easeOut(duration: 0.18), value: isPresented)
    }
}

// MARK: - Buttons inside rows and cards

/// 48 pt pill at the end of a settings row.
struct VesperRowButton: View {
    enum Look { case quiet, white }

    let title: String
    var look: Look = .quiet
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: look == .white ? .bold : .semibold))
                .opacity(isBusy ? 0 : 1)
                .overlay {
                    if isBusy {
                        ProgressView().controlSize(.small).tint(look == .white ? .black : .white)
                    }
                }
                .foregroundStyle(look == .white ? Color.black : Color.white)
                .lineLimit(1)
                .padding(.horizontal, look == .white ? 26 : 24)
                .frame(minHeight: 48)
                .background(Capsule(style: .continuous).fill(look == .white ? Color.white : VesperTheme.secondaryFill))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .fixedSize()
        .accessibilityLabel(title)
    }
}

/// Apple's own Paste button in Vesper's colours: iPadOS doesn't ask for
/// permission each time, because the tap itself is the permission.
struct VesperPasteButton: View {
    var shape: ButtonBorderShape = .capsule
    let onPaste: (String) -> Void

    var body: some View {
        PasteButton(payloadType: String.self) { texts in
            guard let text = texts.first else { return }
            Task { @MainActor in onPaste(text) }
        }
        .labelStyle(.titleOnly)
        .buttonBorderShape(shape)
        .controlSize(.large)
        .font(.system(size: 16, weight: .semibold))
        .tint(Color(white: 0.30))
        .fixedSize()
    }
}

/// White button across the whole card, the one thing to do next.
struct VesperWideButton: View {
    let title: String
    var isBusy = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(VesperFont.primaryButton)
                .opacity(isBusy ? 0 : 1)
                .overlay {
                    if isBusy { ProgressView().tint(.black) }
                }
                .foregroundStyle(isEnabled || isBusy ? Color.black : Color.white.opacity(0.5))
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(
                    Capsule(style: .continuous)
                        .fill(isEnabled || isBusy ? Color.white : VesperTheme.secondaryFill)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(title)
    }
}

/// Two or more choices next to each other; the chosen one is white.
struct VesperSegmentedChoice<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(VesperFont.chip)
                        .foregroundStyle(isSelected ? Color.black : Color.white)
                        .lineLimit(1)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(Capsule(style: .continuous).fill(isSelected ? Color.white : Color.clear))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule(style: .continuous).fill(VesperTheme.chipFill))
        .fixedSize()
    }
}

/// Current value with a small arrow; opens the system menu.
struct VesperMenuValue<Items: View>: View {
    let value: String
    let accessibilityLabel: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: 8) {
                Text(value)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(value)
    }
}
