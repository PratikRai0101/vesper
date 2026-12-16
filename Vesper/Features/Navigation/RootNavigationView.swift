import Observation
import SwiftUI

// MARK: - Navigation model

struct TitleRoute: Hashable {
    let title: Title
}

enum AppDestination: String, CaseIterable, Identifiable, Hashable {
    case home
    case search
    case library
    case downloads
    case sources
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .library: return "Library"
        case .downloads: return "Downloads"
        case .sources: return "Sources"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house.fill"
        case .search: return "magnifyingglass"
        case .library: return "rectangle.stack.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .sources: return "square.stack.3d.up.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

@MainActor
@Observable
final class AppRouter {
    var selection: AppDestination = .home
    var path: [TitleRoute] = []

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    func open(_ destination: AppDestination) {
        path.removeAll()
        selection = destination
    }

    func push(_ title: Title) {
        path.append(TitleRoute(title: title))
    }
}

// MARK: - Root iPadOS shell

struct RootNavigationView: View {
    @Environment(AppContainer.self) private var container
    @State private var router = AppRouter()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showProfileSwitcher = false

    var body: some View {
        @Bindable var router = router
        ZStack {
            VesperTheme.canvas.ignoresSafeArea()

            if container.bootstrapError != nil && !container.profileManager.isBootstrapped {
                bootstrapErrorView
            } else if !container.profileManager.isBootstrapped {
                loadingView
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
                } detail: {
                    NavigationStack(path: $router.path) {
                        destinationView(for: router.selection)
                            .navigationDestination(for: TitleRoute.self) { route in
                                TitleDetailView(title: route.title)
                            }
                    }
                    .environment(router)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            profileToolbarButton
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
                .tint(VesperTheme.accent)
                .environment(router)
                .sheet(isPresented: $showProfileSwitcher) {
                    ProfileSwitcherSheet()
                }
                .onChange(of: router.selection) { _, _ in
                    router.path.removeAll()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Sidebar

    private var selectionBinding: Binding<AppDestination?> {
        Binding(
            get: { router.selection },
            set: { newValue in
                if let newValue {
                    router.selection = newValue
                }
            }
        )
    }

    private var sidebar: some View {
        List(selection: selectionBinding) {
            Section {
                ForEach(AppDestination.allCases) { destination in
                    Label(destination.title, systemImage: destination.systemImage)
                        .font(VesperFont.headline)
                        .foregroundStyle(
                            router.selection == destination
                                ? VesperTheme.textPrimary
                                : VesperTheme.textSecondary
                        )
                        .tag(destination)
                }
            } header: {
                Text("Browse")
                    .font(VesperFont.micro)
                    .foregroundStyle(VesperTheme.textTertiary)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(VesperTheme.canvas)
        .navigationTitle("Vesper")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            sidebarProfileButton
        }
    }

    private var sidebarProfileButton: some View {
        Button {
            showProfileSwitcher = true
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(VesperTheme.surfaceElevated)
                    Image(systemName: activeProfileSymbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(VesperTheme.accent)
                }
                .frame(width: 38, height: 38)
                .overlay(Circle().strokeBorder(VesperTheme.border, lineWidth: 1))

                VStack(alignment: .leading, spacing: 2) {
                    Text(activeProfileName)
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    Text("Switch Profile")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(VesperTheme.textTertiary)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(VesperTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .padding(12)
    }

    private var profileToolbarButton: some View {
        Button {
            showProfileSwitcher = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: activeProfileSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VesperTheme.accent)
                Text(activeProfileName)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(VesperTheme.surfaceElevated)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var activeProfileName: String {
        container.profileManager.activeProfile?.name ?? "Profile"
    }

    private var activeProfileSymbol: String {
        container.profileManager.activeProfile?.avatarSymbol ?? "person.crop.circle"
    }

    // MARK: - Destinations

    @ViewBuilder
    private func destinationView(for destination: AppDestination) -> some View {
        switch destination {
        case .home:
            HomeView()
        case .search:
            SearchView()
        case .library:
            LibraryView()
        case .downloads:
            DownloadsView()
        case .sources:
            SourcesView()
        case .settings:
            SettingsView()
        }
    }

    // MARK: - Bootstrap states

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(.white)
            Text("Preparing Vesper…")
                .font(VesperFont.callout)
                .foregroundStyle(VesperTheme.textSecondary)
        }
    }

    private var bootstrapErrorView: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(VesperTheme.warning)
            Text("Vesper could not load local data")
                .font(VesperFont.title)
                .foregroundStyle(VesperTheme.textPrimary)
            if let error = container.bootstrapError {
                Text(error)
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            Button("Try Again") {
                Task { await container.bootstrap() }
            }
            .buttonStyle(VesperPrimaryButtonStyle())
        }
        .padding(32)
    }
}
