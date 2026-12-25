import SwiftUI

// MARK: - Form text field

/// Board text field: 15 pt label above a 60 pt rounded field with an 18 pt
/// medium value and white 10% fill.
struct VesperTextField: View {
    var label: String? = nil
    let placeholder: String
    @Binding var text: String
    var isSecure: Bool = false
    var systemImage: String? = nil
    var autocapitalization: TextInputAutocapitalization = .never
    var keyboardType: UIKeyboardType = .default
    var isInvalid: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let label, !label.isEmpty {
                Text(label)
                    .font(VesperFont.fieldLabel)
                    .foregroundStyle(VesperTheme.textSecondary)
            }
            HStack(spacing: 12) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                Group {
                    if isSecure {
                        SecureField(
                            "",
                            text: $text,
                            prompt: Text(placeholder).foregroundStyle(Color.white.opacity(0.42))
                        )
                    } else {
                        TextField(
                            "",
                            text: $text,
                            prompt: Text(placeholder).foregroundStyle(Color.white.opacity(0.42))
                        )
                    }
                }
                .font(VesperFont.fieldText)
                .foregroundStyle(VesperTheme.textPrimary)
                .tint(VesperTheme.accent)
                .textInputAutocapitalization(autocapitalization)
                .keyboardType(keyboardType)
                .autocorrectionDisabled()
                .accessibilityLabel(label ?? placeholder)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 60)
            .background(
                RoundedRectangle(cornerRadius: VesperRadius.field, style: .continuous)
                    .fill(VesperTheme.fieldFill)
            )
            .overlay {
                if isInvalid {
                    RoundedRectangle(cornerRadius: VesperRadius.field, style: .continuous)
                        .strokeBorder(VesperTheme.danger, lineWidth: 2)
                }
            }
        }
    }
}

// MARK: - Search field

/// Board search field from the Search boards: 64 pt high, 32 pt radius,
/// leading magnifying glass and a 22 pt query.
struct VesperSearchField: View {
    @Binding var text: String
    var placeholder: String = "Films, series and videos"
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(VesperTheme.textSecondary)
            TextField(
                "",
                text: $text,
                prompt: Text(placeholder).foregroundStyle(VesperTheme.textSecondary)
            )
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(VesperTheme.textPrimary)
            .tint(VesperTheme.accent)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit { onSubmit?() }
            .accessibilityLabel(placeholder)
        }
        .padding(.leading, 24)
        .padding(.trailing, 10)
        .frame(minHeight: 64)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.12))
        )
    }
}

#Preview("Fields") {
    @Previewable @State var apiKey = ""
    @Previewable @State var query = ""
    @Previewable @State var email = "you@example.com"

    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 22) {
            VesperTextField(
                label: "Email",
                placeholder: "you@example.com",
                text: $email,
                systemImage: "envelope"
            )
            VesperTextField(
                label: "TMDB API Key",
                placeholder: "Paste your key",
                text: $apiKey,
                isSecure: true
            )
            VesperSearchField(text: $query)
        }
        .padding(32)
    }
}
