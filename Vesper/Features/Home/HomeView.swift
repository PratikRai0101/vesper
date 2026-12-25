import SwiftUI

struct HomeView: View {
    @Environment(AppContainer.self) var container
    @Environment(AppRouter.self) var router
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @State var recommendations = HomeRecommendationsLoader()
    @State var stremioLoader = HomeStremioLoader()
    @State var stremioResolvingID: String?
    @State var stremioAlertMessage: String?
    @State var continueItems: [ContinueWatchingEntry] = []
    @State var waitedLongEnough = false
    @State var offlinePicks: [TonightPick] = []
    @State var offlineWaiting: [ContinueWatchingEntry] = []
    @State var selectedPickID: String?
    @State var selectedOfflinePickID: String?
    @State var holdEntry: ContinueWatchingEntry?

    @State var startingID: String?
    @State var startTask: Task<Void, Never>?
    @State var pickerContext: StreamPickerContext?
    @State var pickerLoader: TitleStreamsLoader?

    @State var isConnected = true
    @State var homeFeedLoadedOnce = false
    @State var continueLoadedOnce = false

    var manager: ProfileManager { container.profileManager }
    var deck: TonightThreeDeck? { router.tonight.deck }
    var feedLoader: HomeFeedLoader { container.homeFeedLoader }

    // MARK: - Reload keys

    var tmdbKey: String {
        manager.settings.tmdbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasTMDBKey: Bool { !tmdbKey.isEmpty }

    var tmdbLoadKey: String {
        "\(tmdbKey)|\(manager.settings.tmdbBaseURL)"
    }

    var recommendationReloadKey: String {
        guard let profileID = manager.activeProfileID else { return "none" }
        let state = manager.activeProfileState
        let settings = manager.settings
        return [
            profileID.uuidString,
            RecommendationFingerprint.make(profileID: profileID, state: state),
            settings.tmdbAPIKey,
            settings.tmdbBaseURL
        ].joined(separator: "|")
    }

    var continueLoadKey: String {
        let progressPart = manager.watchProgress.map { item in
            "\(item.target.id)|\(item.positionSeconds)|\(item.isCompleted)|\(item.updatedAt.timeIntervalSinceReferenceDate)"
        }.joined(separator: ";")
        let libraryPart = manager.library.map { $0.title.id }.joined(separator: ",")
        return "\(manager.activeProfileID?.uuidString ?? "none")|\(tmdbKey)|\(libraryPart)|\(progressPart)"
    }

    /// Everything the Three picks and offline rows depend on.
    var planSignature: String {
        let state = manager.activeProfileState
        let progress = state.watchProgress.map {
            "\($0.id)|\($0.positionSeconds)|\($0.durationSeconds)|\($0.isCompleted)|\($0.updatedAt.timeIntervalSinceReferenceDate)"
        }.joined(separator: ";")
        let library = state.library.map { "\($0.title.id)|\($0.title.name)" }.joined(separator: ",")
        let feedback = state.recommendations.feedback.map {
            "\($0.titleKey)|\($0.kind.rawValue)"
        }.joined(separator: ",")
        let pool = recommendations.rankedPool.map(\.identity.key).joined(separator: ",")
        let nextUp = recommendations.nextUp.map(\.id).joined(separator: ",")
        let discovery = discoveryTitles.map(\.id).joined(separator: ",")
        let downloads = container.downloadManager.downloads.map {
            "\($0.id)|\($0.state.rawValue)|\($0.titleID)|\($0.episodeID ?? "")|\($0.displayName)"
        }.joined(separator: ",")
        let continueTitles = continueItems.map {
            "\($0.title.id)|\($0.title.name)|\($0.title.backdropPath ?? "")|\($0.title.posterPath ?? "")"
        }.joined(separator: ",")
        return [
            manager.activeProfileID?.uuidString ?? "none",
            hasLoadedEverything ? "all" : "some",
            recommendations.cached?.dayStamp ?? "no day",
            progress, library, feedback, pool, nextUp, discovery, downloads, continueTitles
        ].joined(separator: "¶")
    }

    var libraryIDs: Set<String> {
        Set(manager.library.map { $0.title.id })
    }

    var discoveryTitles: [Title] {
        var regular: [Title] = []
        for shelf in feedLoader.shelves {
            regular.append(contentsOf: shelf.titles)
        }
        regular.append(contentsOf: feedLoader.heroTitles)
        guard manager.settings.blenderStudioEnabled else { return regular }
        let blender = tonightBlenderTitles
        guard let candidate = blender.first else { return regular }
        // One Blender film is offered near the front of discovery; the rest
        // wait behind it so they never crowd out everything else.
        return [candidate] + regular + blender.dropFirst()
    }

    /// One unfinished Blender Studio film, turning over by day, then the rest.
    var tonightBlenderTitles: [Title] {
        let finished = Set(
            manager.watchProgress
                .filter(\.isCompleted)
                .map(\.target.titleID)
        )
        let unfinished = BlenderStudioCatalog.films.filter {
            !finished.contains(BlenderStudioCatalog.title(for: $0).id)
        }
        let pool = unfinished.isEmpty ? BlenderStudioCatalog.films : unfinished
        guard !pool.isEmpty else { return [] }
        let day = Int(Date().timeIntervalSince1970 / 86_400)
        let pick = pool[day % pool.count]
        let rest = BlenderStudioCatalog.films.filter { $0.id != pick.id }
        return [pick].map(BlenderStudioCatalog.title(for:))
            + rest.map(BlenderStudioCatalog.title(for:))
    }

    var discoveryShelves: [HomeShelf] {
        Array(
            feedLoader.shelfSlots
                .compactMap(\.shelf)
                .filter { !$0.titles.isEmpty }
                .prefix(3)
        )
    }

    var personalShelves: [ForYouShelf] {
        Array(recommendations.shelves.prefix(3))
    }

    var selectedPick: TonightPick? {
        guard let deck else { return nil }
        if let selectedPickID,
           let match = deck.current.first(where: { $0.id == selectedPickID }) {
            return match
        }
        return deck.current.first
    }

    var selectedOfflinePick: TonightPick? {
        if let selectedOfflinePickID,
           let match = offlinePicks.first(where: { $0.id == selectedOfflinePickID }) {
            return match
        }
        return offlinePicks.first
    }

    var hasLoadedEverything: Bool {
        recommendations.hasLoaded && homeFeedLoadedOnce && continueLoadedOnce
    }

    /// Waits for the whole choice, so the three don't change while they are
    /// being looked at. A slow network shows what there is after a moment.
    var isInitialLoading: Bool {
        guard isConnected, !hasLoadedEverything,
              !router.tonight.hasSettledDeck(profileID: manager.activeProfileID)
        else { return false }
        return selectedPick == nil || !waitedLongEnough
    }

    var showsEmptyState: Bool {
        guard !isInitialLoading else { return false }
        if selectedPick != nil { return false }
        if !continueItems.isEmpty { return false }
        if !personalShelves.isEmpty || !discoveryShelves.isEmpty { return false }
        return true
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            ZStack(alignment: .top) {
                Group {
                    if isInitialLoading {
                        HomeLoadingView(width: proxy.size.width, layout: layout)
                    } else if !isConnected {
                        offlinePage(width: proxy.size.width, layout: layout)
                    } else {
                        onlinePage(width: proxy.size.width, layout: layout)
                    }
                }
                .blur(radius: holdEntry == nil ? 0 : 18)
                .opacity(holdEntry == nil ? 1 : 0.55)
                .allowsHitTesting(holdEntry == nil)
                .accessibilityHidden(holdEntry != nil)

                if let holdEntry {
                    HomeHoldMenuView(
                        entry: holdEntry,
                        layout: layout,
                        onDismiss: { closeHoldMenu() },
                        onDetails: {
                            let title = holdEntry.title
                            closeHoldMenu()
                            router.push(title)
                        },
                        onStartFromBeginning: {
                            let entry = holdEntry
                            closeHoldMenu()
                            playContinue(entry, fromBeginning: true)
                        },
                        onChooseAnotherStream: {
                            let entry = holdEntry
                            closeHoldMenu()
                            chooseAnotherStream(entry)
                        },
                        onMarkWatched: {
                            let progress = holdEntry.progress
                            closeHoldMenu()
                            Task { try? await container.profileManager.markWatched(progress) }
                        },
                        onRemove: {
                            let progress = holdEntry.progress
                            closeHoldMenu()
                            Task {
                                try? await container.profileManager.removeWatchProgress(
                                    target: progress.target
                                )
                            }
                        }
                    )
                    .transition(.opacity)
                    .zIndex(5)
                }

                if let context = pickerContext, let loader = pickerLoader {
                    StreamPickerOverlay(
                        context: context,
                        loader: loader,
                        onClose: { closePicker() },
                        onPlay: { stream, available in
                            startFromOverlay(
                                context: context,
                                stream: stream,
                                available: available
                            )
                        },
                        onOpenSources: {
                            closePicker()
                            router.open(.sources)
                        },
                        onOpenTitle: { title in
                            closePicker()
                            router.push(title)
                        },
                        onOpenSettings: {
                            closePicker()
                            router.openSettings(.filmInformation)
                        }
                    )
                    .transition(.opacity)
                    .zIndex(6)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: holdEntry?.id)
        }
        .background(VesperTheme.canvas.ignoresSafeArea())
        .onChange(of: planSignature, initial: true) { _, _ in
            rebuildPlan()
        }
        .task(id: tmdbLoadKey) {
            await feedLoader.loadIfNeeded()
            guard !Task.isCancelled else { return }
            homeFeedLoadedOnce = true
        }
        .task(id: recommendationReloadKey) {
            await loadRecommendations(force: false)
        }
        .task(id: continueLoadKey) {
            await loadContinueWatching()
        }
        .task(id: stremioKey) {
            await stremioLoader.load(addons: manager.addons, client: container.stremioClient)
        }
        .task {
            await monitorConnectivity()
        }
        .task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            waitedLongEnough = true
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await feedLoader.handleForeground()
                guard !Task.isCancelled else { return }
                homeFeedLoadedOnce = true
                await loadRecommendations(force: false)
                await loadContinueWatching()
            }
        }
        .refreshable {
            await refreshAll()
        }
        .onDisappear {
            cancelStart()
            if holdEntry != nil { closeHoldMenu() }
        }
        .alert(
            "Stremio Catalog Title",
            isPresented: Binding(
                get: { stremioAlertMessage != nil },
                set: { if !$0 { stremioAlertMessage = nil } }
            )
        ) {
            Button("Open Settings") {
                stremioAlertMessage = nil
                router.openSettings(.filmInformation)
            }
            Button("OK", role: .cancel) {
                stremioAlertMessage = nil
            }
        } message: {
            Text(stremioAlertMessage ?? "")
        }
    }

    // MARK: - Online page

    func onlinePage(width: CGFloat, layout: VesperLayoutClass) -> some View {
        let margin = layout.horizontalMargin
        let contentHeight: CGFloat = layout == .landscape ? 536
            : (layout == .portrait ? 640 : 430)
        let backdropHeight: CGFloat = layout == .landscape ? 834
            : (layout == .portrait ? 900 : 620)
        let heroAreaHeight = selectedPick == nil
            ? (layout == .compact ? 120 : 140)
            : contentHeight

        return ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .top) {
                    if let selected = selectedPick, let deck {
                        HomeHeroStage(
                            picks: deck.current,
                            selectedID: selected.id,
                            layout: layout,
                            width: width,
                            backdropHeight: backdropHeight,
                            contentHeight: contentHeight,
                            isInLibrary: libraryIDs.contains(selected.title.id),
                            isOffline: false,
                            reduceMotion: reduceMotion,
                            onPlay: { play($0) },
                            onToggleLibrary: { toggleLibrary($0.title) },
                            onDetails: { router.push($0.title) }
                        )
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: heroAreaHeight)
                            .id("home-top")

                        if !(deck?.current.isEmpty ?? true) {
                            threeRow(layout: layout, isOffline: false)
                                .padding(.horizontal, margin)
                                .padding(.top, 36)
                        }

                        let startedVideos = Array(manager.picks.started.prefix(6))
                        if !continueItems.isEmpty || !startedVideos.isEmpty {
                            ContinueWatchingRow(
                                entries: continueItems,
                                videos: startedVideos,
                                startingID: startingID,
                                cardWidth: 256,
                                onPlay: { playContinue($0) },
                                onHold: { openHoldMenu($0) }
                            )
                            .padding(.horizontal, margin)
                            .padding(.top, sectionGap(layout))
                        }

                        shelvesSection(layout: layout)
                            .padding(.horizontal, margin)
                            .padding(.top, 40)

                        if showsEmptyState {
                            emptyState
                                .padding(.horizontal, margin)
                                .padding(.top, 8)
                        }

                        Color.clear.frame(height: 40)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .onChange(of: router.scrollToTopSignal) { _, _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                    proxy.scrollTo("home-top", anchor: .top)
                }
            }
        }
    }

    // MARK: - Offline page

    func offlinePage(width: CGFloat, layout: VesperLayoutClass) -> some View {
        let margin = layout.horizontalMargin
        let contentHeight: CGFloat = layout == .landscape ? 536
            : (layout == .portrait ? 640 : 430)
        let backdropHeight: CGFloat = layout == .landscape ? 834
            : (layout == .portrait ? 900 : 620)
        let selected = selectedOfflinePick
        let heroAreaHeight = selected == nil
            ? (layout == .compact ? 120 : 150)
            : contentHeight

        return ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .top) {
                    if let selected {
                        HomeHeroStage(
                            picks: offlinePicks,
                            selectedID: selected.id,
                            layout: layout,
                            width: width,
                            backdropHeight: backdropHeight,
                            contentHeight: contentHeight,
                            isInLibrary: libraryIDs.contains(selected.title.id),
                            isOffline: true,
                            reduceMotion: reduceMotion,
                            onPlay: { playOffline($0) },
                            onToggleLibrary: { toggleLibrary($0.title) },
                            onDetails: { router.push($0.title) }
                        )
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: heroAreaHeight)
                            .id("home-top")

                        if !offlinePicks.isEmpty {
                            threeRow(layout: layout, isOffline: true)
                                .padding(.horizontal, margin)
                                .padding(.top, 36)
                        } else {
                            offlineEmptyState
                                .padding(.horizontal, margin)
                                .padding(.top, 12)
                        }

                        if !offlineWaiting.isEmpty {
                            HomeOfflineWaitingRow(entries: offlineWaiting, cardWidth: 256)
                                .padding(.horizontal, margin)
                                .padding(.top, sectionGap(layout))
                        }

                        Color.clear.frame(height: 40)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .refreshable {
                await refreshAll()
            }
            .onChange(of: router.scrollToTopSignal) { _, _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                    proxy.scrollTo("home-top", anchor: .top)
                }
            }
        }
    }


    func sectionGap(_ layout: VesperLayoutClass) -> CGFloat {
        layout == .landscape ? 64 : 40
    }
}
