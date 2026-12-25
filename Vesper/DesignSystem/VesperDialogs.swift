import SwiftUI

// MARK: - Dialog card

/// Centred dialog surface from the D-* boards: 500 pt wide, 32 pt padding,
/// 36 pt radius, #24262C fill and a deep shadow.
struct VesperDialogCard<Content: View>: View {
    let title: String
    let message: String
    var maxWidth: CGFloat = VesperLayout.dialogWidth
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(VesperFont.dialogTitle)
                .tracking(-0.84)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.system(size: 17))
                .lineSpacing(4)
                .foregroundStyle(VesperTheme.onDarkBody)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            content
        }
        .padding(32)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: VesperRadius.dialog, style: .continuous)
                .fill(VesperTheme.dialog)
        )
        .shadow(color: .black.opacity(0.6), radius: 50, x: 0, y: 36)
    }
}

/// Centred confirmation dialog: destructive action on the left in the red
/// tint, safe answer on the right in white.
struct VesperConfirmationDialog: View {
    let title: String
    let message: String
    let destructiveTitle: String
    let safeTitle: String
    var onDestructive: () -> Void = {}
    var onSafe: () -> Void = {}

    var body: some View {
        VesperDialogCard(title: title, message: message) {
            HStack(spacing: 12) {
                Button(action: onDestructive) {
                    Text(destructiveTitle)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(VesperTheme.destructiveText)
                        .frame(maxWidth: .infinity)
                        .frame(height: VesperLayout.primaryButtonHeight)
                        .background(
                            Capsule(style: .continuous)
                                .fill(VesperTheme.destructiveFill)
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(destructiveTitle)

                Button(action: onSafe) {
                    Text(safeTitle)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: VesperLayout.primaryButtonHeight)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.white)
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(safeTitle)
            }
            .padding(.top, 28)
        }
    }
}

extension View {
    /// Presents the board's centred confirmation dialog over this view.
    func vesperConfirmationDialog(
        isPresented: Binding<Bool>,
        title: String,
        message: String,
        destructiveTitle: String,
        safeTitle: String,
        onDestructive: @escaping () -> Void = {}
    ) -> some View {
        overlay {
            if isPresented.wrappedValue {
                ZStack {
                    VesperTheme.scrim
                        .ignoresSafeArea()
                        .onTapGesture { isPresented.wrappedValue = false }
                    VesperConfirmationDialog(
                        title: title,
                        message: message,
                        destructiveTitle: destructiveTitle,
                        safeTitle: safeTitle,
                        onDestructive: {
                            isPresented.wrappedValue = false
                            onDestructive()
                        },
                        onSafe: { isPresented.wrappedValue = false }
                    )
                    .padding(24)
                }
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .animation(.easeOut(duration: 0.18), value: isPresented.wrappedValue)
    }
}

// MARK: - Sheet card

/// Sheet card from the Add a source and Sign in to Stremio boards: #1B1C21
/// surface, 36 pt radius, 36 pt padding, 34 pt heavy title, sub line and a
/// 48 pt close button.
struct VesperSheetCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var maxWidth: CGFloat = VesperLayout.sheetWidth
    let onClose: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(VesperFont.sheetTitle)
                        .tracking(-1.02)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 17))
                            .lineSpacing(4)
                            .foregroundStyle(VesperTheme.onDarkBody)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                VesperCloseButton(action: onClose)
            }
            .padding(.bottom, 26)
            content
        }
        .padding(36)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: VesperRadius.dialog, style: .continuous)
                .fill(VesperTheme.sheet)
        )
        .shadow(color: .black.opacity(0.6), radius: 50, x: 0, y: 36)
    }
}

#Preview("Dialog and sheet") {
    @Previewable @State var showDialog = true

    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(spacing: 24) {
            VesperSheetCard(
                title: "Sign in to Stremio",
                subtitle: "Copies your addons across, once.",
                onClose: {}
            ) {
                VStack(alignment: .leading, spacing: 20) {
                    VesperTextField(label: "Email", placeholder: "you@example.com", text: .constant("you@example.com"))
                    VesperTextField(label: "Password", placeholder: "Password", text: .constant("secret"), isSecure: true)
                    VesperPrimaryPillButton(title: "Copy my addons") {}
                        .frame(maxWidth: .infinity)
                }
            }
            VesperConfirmationDialog(
                title: "Forget what you like?",
                message: "Picks for Main start again from nothing. Your Library and progress stay.",
                destructiveTitle: "Forget",
                safeTitle: "Cancel"
            )
        }
        .padding(28)
        .vesperConfirmationDialog(
            isPresented: $showDialog,
            title: "Delete Family?",
            message: "Its progress, Library and picks go for good. Downloads and sources stay.",
            destructiveTitle: "Delete",
            safeTitle: "Keep"
        )
    }
}
