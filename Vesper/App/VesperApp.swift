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
                    guard phase == .active else { return }
                    Task { await container.handleAppBecameActive() }
                }
                .fullScreenCover(isPresented: playerPresentedBinding) {
                    if let controller = container.activePlayerController {
                        VesperPlayerView(
                            controller: controller,
                            onClose: {
                                Task { await container.dismissActivePlayer() }
                            },
                            onPlayNextEpisode: { _ in
                                Task { await container.playNextEpisode(from: controller) }
                            }
                        )
                        .id(ObjectIdentifier(controller))
                        .statusBarHidden(true)
                        .persistentSystemOverlays(.hidden)
                    }
                }
        }
    }

    private var playerPresentedBinding: Binding<Bool> {
        Binding(
            get: { container.activePlayerController != nil },
            set: { isPresented in
                if !isPresented {
                    Task { await container.dismissActivePlayer() }
                }
            }
        )
    }
}
