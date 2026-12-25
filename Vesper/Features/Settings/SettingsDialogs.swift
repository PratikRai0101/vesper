import SwiftUI

/// Everything Settings can ask in a card over the page.
enum SettingsDialog: Equatable {
    case forget
    case clearCache(Int64)
    case signIn(TrackerService)
    case signOut(TrackerService)
}

struct SettingsDialogs: ViewModifier {
    @Environment(AppContainer.self) private var container
    @Binding var dialog: SettingsDialog?
    let backup: BackupFlow

    func body(content: Content) -> some View {
        content
            .vesperModal(isPresented: dialog != nil, onDismiss: dismissByTouch) {
                if let dialog { card(for: dialog) }
            }
            .vesperModal(isPresented: backup.candidate != nil, onDismiss: { backup.candidate = nil }) {
                if let candidate = backup.candidate {
                    RestoreBackupDialog(flow: backup, summary: candidate.summary)
                }
            }
    }

    /// A stray touch closes a question, but not a sign-in in progress.
    private func dismissByTouch() {
        if case .signIn = dialog { return }
        dialog = nil
    }

    @ViewBuilder
    private func card(for dialog: SettingsDialog) -> some View {
        let name = container.profileManager.activeProfile?.name ?? "this profile"
        switch dialog {
        case .forget:
            confirmation(
                "Forget what you like?",
                "Picks for \(name) start again from nothing. Your Library and progress stay.",
                "Forget"
            ) { try? await container.profileManager.resetRecommendations() }
        case .clearCache(let bytes):
            confirmation(
                "Clear \(VesperFormat.bytes(bytes))?",
                "Your next few streams may take longer to start. Downloads stay.",
                "Clear"
            ) { await container.clearStreamCache() }
        case .signOut(let service):
            confirmation(
                "Sign out of \(service.name)?",
                "\(name) stops syncing. Everything already on this iPad stays.",
                "Sign out",
                "Stay signed in"
            ) {
                guard var profile = container.profileManager.activeProfile else { return }
                service.setCredentials(nil, on: &profile)
                try? await container.profileManager.updateProfile(profile)
            }
        case .signIn(let service):
            TrackerSignInCard(service: service) { self.dialog = nil }
        }
    }

    private func confirmation(
        _ title: String,
        _ message: String,
        _ action: String,
        _ safe: String = "Cancel",
        perform: @escaping @MainActor () async -> Void
    ) -> some View {
        VesperConfirmationDialog(
            title: title,
            message: message,
            destructiveTitle: action,
            safeTitle: safe,
            onDestructive: {
                dialog = nil
                Task { await perform() }
            },
            onSafe: { dialog = nil }
        )
    }
}
