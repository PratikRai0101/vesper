import SwiftUI

/// Per-Profile recommendation controls in Settings.
struct RecommendationSettingsSection: View {
    @Environment(AppContainer.self) private var container
    @State private var showResetConfirmation = false
    @State private var resetMessage: String?

    private var profileManager: ProfileManager { container.profileManager }

    private var isEnabled: Bool {
        profileManager.recommendationState.onboarding.isEnabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recommendations")
                .font(VesperFont.section)
                .foregroundStyle(VesperTheme.textPrimary)

            if let resetMessage {
                VesperMessageBanner(
                    tone: .success,
                    message: resetMessage,
                    actionTitle: "Dismiss",
                    action: { self.resetMessage = nil }
                )
            }

            VesperCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(VesperTheme.surfaceElevated)
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(VesperTheme.accent)
                        }
                        .frame(width: 34, height: 34)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Personalized recommendations")
                                .font(VesperFont.headline)
                                .foregroundStyle(VesperTheme.textPrimary)
                            Text("Show For You shelves on Home computed on this device from this Profile's Watch Progress, Library, and feedback. Nothing about your taste leaves the device.")
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        Toggle(
                            "",
                            isOn: Binding(
                                get: { isEnabled },
                                set: { newValue in
                                    Task { @MainActor in
                                        try? await profileManager.setRecommendationsEnabled(newValue)
                                    }
                                }
                            )
                        )
                        .labelsHidden()
                        .tint(VesperTheme.accent)
                        .accessibilityLabel("Personalized recommendations")
                    }

                    Rectangle()
                        .fill(VesperTheme.borderSubtle)
                        .frame(height: 1)

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Reset recommendations")
                                .font(VesperFont.headline)
                                .foregroundStyle(VesperTheme.textPrimary)
                            Text("Clears feedback, onboarding choices, and cached recommendations for \(profileManager.activeProfile?.name ?? "this Profile").")
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button {
                            showResetConfirmation = true
                        } label: {
                            Label("Reset", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(VesperSecondaryButtonStyle(tint: VesperTheme.danger))
                        .accessibilityLabel("Reset recommendations for this Profile")
                    }
                }
            }
        }
        .confirmationDialog(
            "Reset recommendations?",
            isPresented: $showResetConfirmation
        ) {
            Button("Reset Recommendations", role: .destructive) {
                Task { @MainActor in
                    do {
                        try await profileManager.resetRecommendations()
                        resetMessage = "Recommendations were reset for this Profile."
                    } catch {
                        resetMessage = nil
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears feedback and cached taste for the active Profile only. Library and Watch Progress are kept.")
        }
    }
}
