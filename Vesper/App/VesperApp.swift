import SwiftUI

@main
@MainActor
struct VesperApp: App {
    @State private var container: AppContainer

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
