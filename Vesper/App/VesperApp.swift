import SwiftUI

@main
@MainActor
struct VesperApp: App {
    @State private var profileManager: ProfileManager
    @State private var bootstrapError: String?

    init() {
        let store = LocalStore()
        _profileManager = State(initialValue: ProfileManager(store: store))
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 12) {
                    Text("Vesper")
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    if let profile = profileManager.activeProfile {
                        Text(profile.name)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.white.opacity(0.6))
                    } else if let bootstrapError {
                        Text(bootstrapError)
                            .font(.footnote)
                            .foregroundStyle(.red.opacity(0.85))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    } else {
                        ProgressView()
                            .tint(.white)
                    }
                }
            }
            .environment(profileManager)
            .preferredColorScheme(.dark)
            .task {
                do {
                    try await profileManager.bootstrap()
                } catch {
                    bootstrapError = error.localizedDescription
                }
            }
        }
    }
}
