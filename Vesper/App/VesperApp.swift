import SwiftUI

@main
@MainActor
struct VesperApp: App {
    @UIApplicationDelegateAdaptor(VesperAppDelegate.self) private var appDelegate
    @State private var container: AppContainer
    @Environment(\.scenePhase) private var scenePhase

    init() {
        _container = State(initialValue: AppContainer())
    }

    var body: some Scene {
        WindowGroup {
            RootNavigationView()
                .environment(container)
                .environment(container.profileManager)
                .preferredColorScheme(.dark)
                .task {
                    await container.bootstrap()
                }
                .onChange(of: scenePhase) { _, phase in
                    container.downloadManager.appActivityChanged(isActive: phase == .active)
                    guard phase == .active else { return }
                    Task { await container.handleAppBecameActive() }
                }
        }
    }
}
