import Observation
import SwiftUI

// MARK: - Navigation model

enum AppRoute: Hashable {
    case title(Title)
    case more(MoreListSource)
    case sources
    case settings(SettingsSection)
    case profiles
    /// `nil` starts a new Profile.
    case editProfile(UUID?)
    case pick(PickVideo)
    case pickPlayer(PickVideo)
    case tunePicks
    case picksKnowledge
    case watchedPicks
    case studio
    case studioSeries(String)
}

enum AppDestination: String, CaseIterable, Identifiable, Hashable {
    case home
    case picks
    case search
    case library
    case downloads
    case sources
    case settings

    /// Text tabs shown in the glass top bar, left to right. Search is the icon
    /// button at the leading end and is handled separately.
    static let barTabs: [AppDestination] = [.home, .picks, .library, .downloads]

    var id: String { rawValue }

    var isTab: Bool {
        switch self {
        case .home, .picks, .search, .library, .downloads: return true
        case .sources, .settings: return false
        }
    }

    var title: String {
        switch self {
        case .home: return "Home"
        case .picks: return "Picks"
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
        case .picks: return "sparkles"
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
    var path: [AppRoute] = []
    /// Tapping the active tab bumps this so that page scrolls back to the top.
    private(set) var scrollToTopSignal = 0
    /// True while Home's long-press menu covers the page so the chrome dims.
    var modalOverlayActive = false
    /// Home is rebuilt on every tab change; its three picks are not.
    var tonight = TonightThreeSession()
    /// Set once the network state is known, so Home trusts "offline" at once.
    @ObservationIgnored var hasCheckedConnection = false

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    /// Switches tab, or pushes Sources/Settings as full pages with a back
    /// button. Tapping the active tab scrolls it to the top.
    func open(_ destination: AppDestination) {
        switch destination {
        case .sources:
            path.append(.sources)
        case .settings:
            path.append(.settings(.watching))
        default:
            selectTab(destination)
        }
    }

    func openSettings(_ section: SettingsSection) {
        path.append(.settings(section))
    }

    func push(_ title: Title) {
        path.append(.title(title))
    }

    func openMore(_ source: MoreListSource) {
        path.append(.more(source))
    }

    func openStudio() {
        path.append(.studio)
    }

    func openStudioSeries(_ id: String) {
        path.append(.studioSeries(id))
    }

    func open(_ item: BlenderStudioShelfItem) {
        switch item.destination {
        case .film(let film): push(BlenderStudioCatalog.title(for: film))
        case .series(let series): openStudioSeries(series.id)
        }
    }

    func goBack() {
        guard !path.isEmpty else { return }
        path.removeLast()
    }

    var currentTitleRoute: Title? {
        if case .title(let title) = path.last { return title }
        return nil
    }

    /// The glass bar and profile button show only on the root tabs. Pushed
    /// Title pages and Sources/Settings use their back button instead.
    var showsTopBar: Bool {
        path.isEmpty && selection.isTab
    }

    private func selectTab(_ destination: AppDestination) {
        if selection == destination, path.isEmpty {
            scrollToTopSignal += 1
            return
        }
        path.removeAll()
        selection = destination
    }
}

// MARK: - Root iPadOS shell

struct RootNavigationView: View {
    @Environment(AppContainer.self) private var container
    @State private var router = AppRouter()
    @State private var showAccountMenu = false
    @State private var vpnSnapshot = P2PNetworkSnapshot()
    /// Decided once, when local data is loaded; the steps themselves change
    /// what that decision looks at.
    @State private var welcomeStep: WelcomeStep??

    var body: some View {
        @Bindable var router = router
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            ZStack(alignment: .top) {
                VesperTheme.pageBackground.ignoresSafeArea()

                if container.bootstrapError != nil && !container.profileManager.isBootstrapped {
                    bootstrapErrorView
                } else if !container.profileManager.isBootstrapped {
                    loadingView
                } else if case .some(.some(let step)) = welcomeStep {
                    WelcomeView(step: step) {
                        withAnimation(.easeOut(duration: 0.3)) { welcomeStep = .some(nil) }
                    }
                } else if welcomeStep == nil {
                    loadingView.onAppear {
                        welcomeStep = .some(WelcomeRules.start(for: container.profileManager))
                    }
                } else {
                    NavigationStack(path: $router.path) {
                        destinationView(for: router.selection)
                            .toolbar(.hidden, for: .navigationBar)
                            .navigationDestination(for: AppRoute.self) { route in
                                switch route {
                                case .title(let title):
                                    TitleDetailView(title: title)
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .more(let source):
                                    MoreListView(source: source)
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .sources:
                                    SourcesView()
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .settings(let section):
                                    SettingsView(section: section)
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .profiles:
                                    ProfilesView()
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .editProfile(let id):
                                    ProfileEditView(profileID: id)
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .pick(let video):
                                    PickVideoView(video: video)
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .pickPlayer(let video):
                                    PickPlayerView(video: video)
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .tunePicks:
                                    TunePicksView()
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .picksKnowledge:
                                    PicksKnowledgeView()
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .watchedPicks:
                                    WatchedPicksView()
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .studio:
                                    StudioView()
                                        .hidesNavigationBarKeepingSwipeBack()
                                case .studioSeries(let id):
                                    StudioSeriesView(seriesID: id)
                                        .hidesNavigationBarKeepingSwipeBack()
                                }
                            }
                    }

                    if router.showsTopBar, container.profileManager.activeProfile != nil {
                        dimmedForModal {
                            RootHeaderView(
                                layout: layout,
                                isMenuOpen: showAccountMenu,
                                activeName: container.profileManager.activeProfile?.name ?? "",
                                picture: container.profileManager.activeProfile.map(container.profileManager.picture(for:)),
                                onProfile: {
                                    // The keyboard from Search would cover the menu's lower half.
                                    UIApplication.shared.sendAction(
                                        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
                                    )
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        showAccountMenu.toggle()
                                    }
                                }
                            )
                        }
                        .zIndex(3)
                    }

                    if showAccountMenu {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { closeAccountMenu() }
                            .transition(.opacity)
                            .zIndex(1)
                    }

                    if showAccountMenu {
                        accountMenu(width: min(VesperLayout.menuWidth, max(296, proxy.size.width - 32)), layout: layout)
                            .padding(.top, 84)
                            .padding(.trailing, layout == .compact ? 16 : 32)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .transition(.opacity)
                            .zIndex(4)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .environment(router)
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .presentsPlayer(router: router)
        .onChange(of: showAccountMenu) { _, isOpen in
            if isOpen {
                vpnSnapshot = container.p2pGuard.currentSnapshot()
            }
        }
        .task(id: showAccountMenu) {
            guard showAccountMenu else { return }
            while !Task.isCancelled {
                vpnSnapshot = container.p2pGuard.currentSnapshot()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .onChange(of: router.selection) { _, _ in
            showAccountMenu = false
        }
        .task(id: container.profileManager.activeProfileID) {
            // Today's Picks are ready before they are opened, for viewers who
            // use them. Home loads first.
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, container.picks.edition != nil else { return }
            await container.picks.prepare()
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Top chrome

    @ViewBuilder
    private func dimmedForModal<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if router.modalOverlayActive {
            content()
                .blur(radius: 16)
                .opacity(0.5)
                .allowsHitTesting(false)
        } else {
            content()
        }
    }

    private func closeAccountMenu() {
        withAnimation(.easeOut(duration: 0.16)) {
            showAccountMenu = false
        }
    }

    private func accountMenu(width: CGFloat, layout: VesperLayoutClass) -> some View {
        let manager = container.profileManager
        let model = AccountMenuModel(
            profiles: manager.profiles,
            activeProfileID: manager.activeProfileID,
            addons: manager.addons,
            plugins: manager.plugins,
            vpnSnapshot: vpnSnapshot
        )
        return AccountMenuView(
            model: model,
            width: width,
            onClose: { closeAccountMenu() },
            onSwitched: {
                closeAccountMenu()
                router.path.removeAll()
                router.open(.home)
            },
            onShowProfiles: {
                closeAccountMenu()
                router.path.append(.profiles)
            },
            onOpenSources: {
                closeAccountMenu()
                router.open(.sources)
            },
            onOpenSettings: {
                closeAccountMenu()
                router.open(.settings)
            },
            onOpenVPN: {
                closeAccountMenu()
                router.openSettings(.torrents)
            }
        )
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
            SettingsView(section: .watching)
        case .picks:
            PicksView()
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            .buttonStyle(VesperWhitePillButtonStyle())
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Header (glass bar + profile)

private struct RootHeaderView: View {
    let layout: VesperLayoutClass
    let isMenuOpen: Bool
    let activeName: String
    let picture: ProfilePicture?
    let onProfile: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RootTopBarView()
                .frame(maxWidth: .infinity)
                .padding(.top, VesperLayout.topBarTop)
            Button(action: onProfile) {
                VesperProfileAvatar(picture: picture, size: 44)
                    .overlay(
                        Circle().strokeBorder(
                            Color.white.opacity(isMenuOpen ? 1 : 0.85),
                            lineWidth: isMenuOpen ? 3 : 2
                        )
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("Profile, sources and settings")
            .accessibilityValue(activeName)
            .accessibilityIdentifier("AccountMenuButton")
            .padding(.top, 26)
            .padding(.trailing, layout == .compact ? 16 : 32)
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

// MARK: - Glass top bar

private struct RootTopBarView: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        HStack(spacing: 2) {
            searchButton
            ForEach(AppDestination.barTabs) { destination in
                tabButton(destination)
            }
        }
        .padding(4)
        .vesperGlass(in: Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Navigation")
    }

    private var searchButton: some View {
        let isActive = router.selection == .search
        return Button {
            router.open(.search)
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isActive ? Color.black : Color.white)
                .frame(width: 48, height: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(isActive ? Color.white : Color.clear)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func tabButton(_ destination: AppDestination) -> some View {
        let isActive = router.selection == destination
        return Button {
            router.open(destination)
        } label: {
            Text(destination.title)
                .font(VesperFont.navLabel)
                .foregroundStyle(isActive ? Color.black : Color.white)
                .padding(.horizontal, 20)
                .frame(height: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(isActive ? Color.white : Color.clear)
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(destination.title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

#Preview("Top bar") {
    ZStack(alignment: .top) {
        VesperTheme.pageBackground.ignoresSafeArea()
        RootTopBarView()
            .environment(AppRouter())
            .padding(.top, 22)
    }
    .frame(width: 900, height: 140)
}
