import Foundation
import Observation

// MARK: - Tracker client configuration

/// Device-wide OAuth client credentials for Trakt and Simkl. Vesper is
/// self-hosted: each viewer supplies their own tracker API application
/// credentials, which are stored locally in `UserDefaults`.
struct TrackerClientConfiguration: Equatable, Sendable {
    var traktClientID: String = ""
    var traktClientSecret: String = ""
    var simklClientID: String = ""

    static let traktClientIDKey = "vesper.tracker.traktClientID"
    static let traktClientSecretKey = "vesper.tracker.traktClientSecret"
    static let simklClientIDKey = "vesper.tracker.simklClientID"
}

// MARK: - Playback start policy

enum StreamStartOutcome: Equatable, Sendable {
    case autoPlay(stream: RankedStream, available: [RankedStream])
    case openPicker(message: String?)
}

/// Decides between Instant Auto-Play and the Stream Picker for the active
/// Profile's `StreamStartMode`, falling back to the picker with an actionable
/// message when no allowed Stream exists.
enum StreamStartPolicy {
    static func decide(
        rankedStreams: [RankedStream],
        streamStartMode: StreamStartMode
    ) -> StreamStartOutcome {
        switch streamStartMode {
        case .picker:
            return .openPicker(message: nil)
        case .autoPlay:
            let ranker = StreamRanker(
                networkGuard: P2PNetworkGuard(snapshotProvider: { P2PNetworkSnapshot() })
            )
            if let picked = ranker.pickAutoPlayStream(from: rankedStreams) {
                return .autoPlay(stream: picked, available: rankedStreams)
            }
            if rankedStreams.isEmpty {
                return .openPicker(
                    message: "No Streams were found. Install an Addon or Plugin in Sources, or download a Title for offline playback."
                )
            }
            if !rankedStreams.filter({ $0.guardDecision.blockReason != nil }).isEmpty {
                let reasons = Set(rankedStreams.compactMap { $0.guardDecision.blockReason })
                let detail: String
                if reasons.contains(.vpnRequired) && reasons.contains(.wifiRequired) {
                    detail = "VPN and Wi-Fi are both required by P2P safety settings."
                } else if reasons.contains(.vpnRequired) {
                    detail = "Connect a VPN or relax VPN-only P2P Lock in Settings."
                } else {
                    detail = "Connect to Wi-Fi or relax Wi-Fi-only P2P in Settings."
                }
                return .openPicker(
                    message: "All P2P Streams are blocked by P2P safety settings. \(detail)"
                )
            }
            if rankedStreams.contains(where: \.opensWebPage) {
                return .openPicker(
                    message: "The only Streams found are links that open a web page instead of a video."
                )
            }
            return .openPicker(message: "No playable Stream is currently allowed.")
        }
    }
}

enum TMDBKeyValidation: Equatable, Sendable {
    case empty
    case checking
    case valid
    case invalid(String)
    case unreachable(String)
}

enum AppContainerError: Error, LocalizedError, Equatable {
    case invalidURL
    case localFileAlreadyDownloaded
    case downloadNotOffered

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid http or https URL."
        case .localFileAlreadyDownloaded:
            return "This local Download is already saved on the iPad."
        case .downloadNotOffered:
            return "This one is play only. There is no download for it."
        }
    }
}

// MARK: - Live settings box

/// Thread-safe snapshot of device-wide settings so `TMDBClient` can read the
/// current API key dynamically from any isolation domain.
private final class SettingsLiveBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppSettings

    init(_ settings: AppSettings) {
        self.stored = settings
    }

    var settings: AppSettings {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

// MARK: - AppContainer

/// Owns the long-lived Vesper services and coordinates playback, Settings
/// synchronization, downloads, sources, and backups for the SwiftUI tree.
@MainActor
@Observable
final class AppContainer {
    let localStore: LocalStore
    let profileManager: ProfileManager
    let tmdbClient: TMDBClient
    let cinemetaClient: CinemetaFallbackClient
    let recommendationService: RecommendationService
    let homeFeedLoader: HomeFeedLoader
    let searchLoader: SearchLoader
    let stremioClient: StremioAddonClient
    let jsPluginRuntime: JSPluginRuntime
    let pluginRepositoryManager: PluginRepositoryManager
    let torrentEngine: TorrentEngineProtocol
    let streamCacheManager: StreamCacheManager
    let backgroundKeepAlive: BackgroundDownloadKeepAlive
    let downloadManager: DownloadManager
    let p2pGuard: P2PNetworkGuard
    let streamAggregator: StreamAggregator
    let blenderStudioSource: BlenderStudioSource
    let webPageLinks: WebPageLinks
    let playbackLog: PlaybackLog
    let skipSegmentResolver: SkipSegmentResolver
    let picks: PicksModel
    private(set) var syncCoordinator: SyncCoordinator

    private(set) var activePlayerController: PlayerController?
    private(set) var bootstrapError: String?
    private(set) var trackerConfiguration: TrackerClientConfiguration

    @ObservationIgnored private let settingsBox: SettingsLiveBox
    @ObservationIgnored private var isObservingSettings = false
    @ObservationIgnored private var lastAppliedSettings: AppSettings?
    @ObservationIgnored private var hasCompletedInitialBootstrap = false
    @ObservationIgnored private var prewarmTask: Task<Void, Never>?
    @ObservationIgnored private var didScheduleTorrentPrewarm = false
    @ObservationIgnored private var didPrewarmTorrentEngine = false
    @ObservationIgnored private let networkPathObserver: NetworkPathObserver
    @ObservationIgnored private var networkPathObserverID: UUID?
    @ObservationIgnored private let p2pPollInterval: TimeInterval
    @ObservationIgnored private var p2pPollTask: Task<Void, Never>?
    @ObservationIgnored private var p2pPollGeneration = 0
    @ObservationIgnored private var p2pTrafficAllowed: Bool?
    @ObservationIgnored private var isEngineRunning = false
    @ObservationIgnored private var didObserveEngineRunningState = false

    var isP2PPollingActive: Bool { p2pPollTask != nil }

    // MARK: - Init

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        localStore: LocalStore? = nil,
        torrentEngine: TorrentEngineProtocol? = nil,
        backgroundKeepAlive: BackgroundDownloadKeepAlive? = nil,
        p2pGuard: P2PNetworkGuard? = nil,
        stremioClient: StremioAddonClient = StremioAddonClient(),
        pluginRuntime: JSPluginRuntime = JSPluginRuntime(),
        pluginRepositoryManager: PluginRepositoryManager? = nil,
        skipSegmentResolver: SkipSegmentResolver = SkipSegmentResolver(),
        syncCoordinator: SyncCoordinator? = nil,
        traktClient: TraktClient? = nil,
        simklClient: SimklClient? = nil,
        downloadsDirectory: URL? = nil,
        cacheDirectory: URL? = nil,
        networkPathObserver: NetworkPathObserver? = nil,
        directDownloadTransport: DirectDownloadTransport? = nil,
        p2pPollInterval: TimeInterval = 2.0
    ) {
        let store = localStore ?? LocalStore()
        let manager = ProfileManager(store: store)
        let settings = manager.settings
        let box = SettingsLiveBox(settings)

        let resolvedDownloadsDirectory = downloadsDirectory
            ?? (localStore != nil
                ? store.baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
                : LocalStore.defaultBaseDirectory().appendingPathComponent("Downloads", isDirectory: true))

        let engine: TorrentEngineProtocol = torrentEngine ?? TorrentEngine(
            config: .persistent(
                baseDirectory: store.baseDirectory,
                downloadsDirectory: resolvedDownloadsDirectory
            )
        )
        let keepAlive = backgroundKeepAlive
            ?? BackgroundDownloadKeepAlive(isEnabled: settings.backgroundDownloadKeepAlive)
        let guardInstance = p2pGuard ?? P2PNetworkGuard()

        let cacheManager = StreamCacheManager(
            engine: engine,
            profileManager: manager,
            cacheDirectory: cacheDirectory
        )

        let pluginCacheDirectory = pluginRepositoryManager?.cacheDirectory
            ?? (localStore != nil
                ? store.baseDirectory.appendingPathComponent("Plugins", isDirectory: true)
                : LocalStore.defaultBaseDirectory().appendingPathComponent("Plugins", isDirectory: true))
        let repoManager = pluginRepositoryManager
            ?? PluginRepositoryManager(cacheDirectory: pluginCacheDirectory)

        let downloader = DownloadManager(
            profileManager: manager,
            torrentEngine: engine,
            streamCacheManager: cacheManager,
            backgroundKeepAlive: keepAlive,
            p2pGuard: guardInstance,
            directTransport: directDownloadTransport,
            downloadsDirectory: resolvedDownloadsDirectory
        )

        let tmdb = TMDBClient(
            apiKeyProvider: { box.settings.tmdbAPIKey },
            baseURLProvider: {
                TMDBClient.resolvedBaseURL(from: box.settings.tmdbBaseURL)
            }
        )
        let cinemeta = CinemetaFallbackClient(
            stremioClient: StremioAddonClient(session: .shared, perAddonTimeout: 5)
        )
        let recommendationService = RecommendationService(
            store: store,
            tmdbClient: tmdb,
            cinemetaClient: cinemeta,
            tmdbKeyProvider: { box.settings.tmdbAPIKey }
        )
        let homeFeedLoader = HomeFeedLoader(
            tmdbClient: tmdb,
            cinemetaClient: cinemeta,
            tmdbKeyProvider: { box.settings.tmdbAPIKey },
            loadKeyProvider: {
                let settings = box.settings
                let base = TMDBClient.resolvedBaseURL(from: settings.tmdbBaseURL).absoluteString
                return "\(settings.tmdbAPIKey)|\(base)"
            }
        )
        let searchLoader = SearchLoader(
            tmdbKeyProvider: { box.settings.tmdbAPIKey },
            tmdbSearch: { try await tmdb.search(query: $0) },
            cinemetaSearch: { try await cinemeta.search(query: $0) },
            localSearch: { query in
                BlenderStudioCatalog.search(query, enabled: box.settings.blenderStudioEnabled)
            }
        )

        let blenderStudioSource = BlenderStudioSource(
            cache: BlenderStudioFileCache(directory: store.baseDirectory)
        )
        let aggregator = StreamAggregator(
            profileManager: manager,
            stremioClient: stremioClient,
            pluginRuntime: pluginRuntime,
            pluginRepositoryManager: repoManager,
            downloadManager: downloader,
            tmdbClient: tmdb,
            blenderStudio: blenderStudioSource,
            blenderEnabled: { box.settings.blenderStudioEnabled }
        )

        let config: TrackerClientConfiguration
        let coordinator: SyncCoordinator
        if let syncCoordinator {
            config = TrackerClientConfiguration()
            coordinator = syncCoordinator
        } else if traktClient != nil || simklClient != nil {
            config = TrackerClientConfiguration()
            coordinator = SyncCoordinator(traktClient: traktClient, simklClient: simklClient)
        } else {
            config = Self.loadTrackerConfiguration()
            coordinator = Self.makeSyncCoordinator(configuration: config)
        }

        self.localStore = store
        self.profileManager = manager
        self.settingsBox = box
        self.tmdbClient = tmdb
        self.cinemetaClient = cinemeta
        self.recommendationService = recommendationService
        self.homeFeedLoader = homeFeedLoader
        self.searchLoader = searchLoader
        self.stremioClient = stremioClient
        self.jsPluginRuntime = pluginRuntime
        self.pluginRepositoryManager = repoManager
        self.torrentEngine = engine
        self.streamCacheManager = cacheManager
        self.backgroundKeepAlive = keepAlive
        self.downloadManager = downloader
        self.p2pGuard = guardInstance
        self.streamAggregator = aggregator
        self.blenderStudioSource = blenderStudioSource
        self.webPageLinks = WebPageLinks(directory: store.baseDirectory)
        self.playbackLog = PlaybackLog(directory: store.baseDirectory)
        self.skipSegmentResolver = skipSegmentResolver
        self.picks = PicksModel(manager: manager)
        self.syncCoordinator = coordinator
        self.trackerConfiguration = config
        self.networkPathObserver = networkPathObserver ?? .shared
        self.p2pPollInterval = max(0.005, p2pPollInterval)

        self.backgroundKeepAlive.isEnabled = settings.backgroundDownloadKeepAlive
        cacheManager.onEngineRestart = { [weak self] in
            await self?.recoverAfterEngineRestart()
        }
        downloader.onEngineRestart = { [weak self] in
            await self?.recoverAfterEngineRestart()
        }
        downloader.streamResolver = { [weak self] item, previous in
            await self?.resolveDirectDownloadSource(for: item, previous: previous)
        }
        ensureSettingsObservation()
    }

    // MARK: - Bootstrap

    func bootstrap() async {
        if !profileManager.isBootstrapped {
            do {
                try await profileManager.bootstrap()
                bootstrapError = nil
            } catch {
                bootstrapError = error.localizedDescription
                return
            }
        }
        applyCurrentSettings()
        await registerEngineRunningObserverIfNeeded()
        registerNetworkPathObserverIfNeeded()
        await applyP2PTrafficPolicyFromSystem()
        await downloadManager.refresh()
        hasCompletedInitialBootstrap = true
        ensureSettingsObservation()
        scheduleTorrentEnginePrewarm()
    }

    // MARK: - Foreground engine health

    /// Called when the app returns to the foreground. Re-applies the current
    /// network P2P rules, then probes a warm engine because iPadOS suspension
    /// can kill the engine's local sockets while leaving its handle alive.
    func handleAppBecameActive() async {
        guard profileManager.isBootstrapped else { return }
        await applyP2PTrafficPolicyFromSystem()
        _ = await refreshTorrentEngineHealth()
        await downloadManager.refresh()
    }

    /// Probes the engine's local HTTP server (only while running and allowed)
    /// and repairs service state when the engine had to be restarted.
    @discardableResult
    func refreshTorrentEngineHealth() async -> TorrentEngineHealth {
        let health = await torrentEngine.ensureEngineHealthy()
        if health == .restarted {
            await recoverAfterEngineRestart()
        }
        return health
    }

    /// Rebuilds stale torrent-ID mappings and resumes Downloads after the
    /// engine restarted. Restored torrents come back paused under new IDs.
    private func recoverAfterEngineRestart() async {
        isEngineRunning = true
        updateP2PPolling()
        await streamCacheManager.recoverAfterEngineRestart()
        // Before Downloads, whose re-adds can take a while.
        activePlayerController?.handleTorrentEngineRestarted()
        await downloadManager.recoverAfterEngineRestart()
    }

    // MARK: - P2P traffic gating and network observation

    private var isStrictP2PSettingEnabled: Bool {
        let settings = profileManager.settings
        return settings.vpnOnlyP2P || settings.wifiOnlyP2P
    }

    private func currentP2PAllowed() -> Bool {
        p2pGuard.decision(settings: profileManager.settings).isAllowed
    }

    private func registerEngineRunningObserverIfNeeded() async {
        guard !didObserveEngineRunningState else { return }
        didObserveEngineRunningState = true
        await torrentEngine.observeRunningState { [weak self] running in
            Task { @MainActor [weak self] in
                self?.handleEngineRunningStateChange(running)
            }
        }
        await torrentEngine.observeIdleStop { @MainActor @Sendable [weak self] in
            self?.streamCacheManager.forgetTorrentIDs()
            self?.downloadManager.forgetTorrentIDs()
        }
    }

    private func registerNetworkPathObserverIfNeeded() {
        guard networkPathObserverID == nil else { return }
        networkPathObserverID = networkPathObserver.addObserver { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.handleNetworkPathChange()
            }
        }
    }

    private func handleNetworkPathChange() async {
        guard profileManager.isBootstrapped else { return }
        await applyP2PTrafficPolicyFromSystem()
        updateP2PPolling()
        await downloadManager.refresh()
    }

    private func handleEngineRunningStateChange(_ running: Bool) {
        isEngineRunning = running
        updateP2PPolling()
        if running {
            Task { await streamCacheManager.cleanUpOrphanedDirectories() }
        }
    }

    private func applyP2PTrafficPolicyFromSystem() async {
        guard profileManager.isBootstrapped else { return }
        let allowed = currentP2PAllowed()
        await applyP2PTrafficPolicy(allowed: allowed)
    }

    private func applyP2PTrafficPolicy(allowed: Bool) async {
        let previous = p2pTrafficAllowed
        if previous == allowed {
            if !allowed {
                let running = await torrentEngine.isRunning()
                if running {
                    await torrentEngine.setP2PTrafficAllowed(false)
                    isEngineRunning = false
                    updateP2PPolling()
                }
            } else {
                updateP2PPolling()
            }
            return
        }
        p2pTrafficAllowed = allowed
        await torrentEngine.setP2PTrafficAllowed(allowed)
        Task { @MainActor [weak self] in
            await self?.downloadManager.refresh()
        }
        if !allowed {
            isEngineRunning = false
            didPrewarmTorrentEngine = false
            prewarmTask?.cancel()
            prewarmTask = nil
            stopP2PPolling()
            return
        }
        updateP2PPolling()
        if didScheduleTorrentPrewarm && !didPrewarmTorrentEngine {
            Task { @MainActor [weak self] in
                _ = await self?.prewarmTorrentEngineIfAllowed()
            }
        }
    }

    private func updateP2PPolling() {
        let shouldPoll = isStrictP2PSettingEnabled && isEngineRunning
        if shouldPoll {
            guard p2pPollTask == nil else { return }
            p2pPollGeneration += 1
            let generation = p2pPollGeneration
            let interval = p2pPollInterval
            p2pPollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    let shouldContinue = self.map {
                        $0.isStrictP2PSettingEnabled && $0.isEngineRunning
                    } ?? false
                    if !shouldContinue { break }
                    let nanoseconds = UInt64(max(0.005, interval) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                    if Task.isCancelled { break }
                    guard let self else { return }
                    if !self.isStrictP2PSettingEnabled || !self.isEngineRunning {
                        break
                    }
                    await self.applyP2PTrafficPolicyFromSystem()
                }
                if let self, self.p2pPollGeneration == generation {
                    self.p2pPollTask = nil
                }
            }
        } else {
            stopP2PPolling()
        }
    }

    private func stopP2PPolling() {
        p2pPollGeneration += 1
        p2pPollTask?.cancel()
        p2pPollTask = nil
    }

    // MARK: - Torrent engine warm start

    private func scheduleTorrentEnginePrewarm(delayNanoseconds: UInt64 = 350_000_000) {
        guard !didScheduleTorrentPrewarm else { return }
        didScheduleTorrentPrewarm = true
        prewarmTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard let self, !Task.isCancelled else { return }
            _ = await self.prewarmTorrentEngineIfAllowed()
        }
    }

    /// Starts the engine (DHT warm-up, restored paused torrents) only when an
    /// enabled source can supply torrents and the P2P safety toggles allow P2P
    /// on the current network. Returns whether the engine was started.
    @discardableResult
    func prewarmTorrentEngineIfAllowed() async -> Bool {
        if didPrewarmTorrentEngine {
            let running = await torrentEngine.isRunning()
            if running { return true }
            didPrewarmTorrentEngine = false
        }
        let allowed = TorrentPrewarmPolicy.shouldPrewarm(
            settings: profileManager.settings,
            guard: p2pGuard,
            addons: profileManager.addons,
            plugins: profileManager.plugins
        )
        guard allowed, currentP2PAllowed() else { return false }
        if p2pTrafficAllowed != true {
            p2pTrafficAllowed = true
            await torrentEngine.setP2PTrafficAllowed(true)
        }
        do {
            _ = try await torrentEngine.start()
            guard currentP2PAllowed() else { return false }
            let running = await torrentEngine.isRunning()
            guard running else { return false }
            didPrewarmTorrentEngine = true
            isEngineRunning = true
            updateP2PPolling()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Settings observation & propagation

    private func ensureSettingsObservation() {
        guard !isObservingSettings else { return }
        isObservingSettings = true
        armSettingsObservation()
    }

    private func armSettingsObservation() {
        withObservationTracking {
            _ = self.profileManager.sharedState
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyCurrentSettings()
                await self.applyP2PTrafficPolicyFromSystem()
                self.armSettingsObservation()
            }
        }
    }

    private func applyCurrentSettings() {
        let settings = profileManager.settings
        let settingsChanged = lastAppliedSettings != settings
        lastAppliedSettings = settings
        settingsBox.settings = settings
        if backgroundKeepAlive.isEnabled != settings.backgroundDownloadKeepAlive {
            backgroundKeepAlive.isEnabled = settings.backgroundDownloadKeepAlive
        }
        updateP2PPolling()
        if settingsChanged, hasCompletedInitialBootstrap {
            Task { @MainActor [weak self] in
                await self?.downloadManager.refresh()
            }
        }
    }

    /// Synchronizes `BackgroundDownloadKeepAlive.isEnabled` with the device-wide
    /// `AppSettings.backgroundDownloadKeepAlive` preference.
    func syncBackgroundKeepAlivePreference() {
        applyCurrentSettings()
    }

    func updateSettings(_ newSettings: AppSettings) async throws {
        try await profileManager.updateSettings(newSettings)
        applyCurrentSettings()
        await applyP2PTrafficPolicyFromSystem()
    }

    func updateSettings(_ mutate: (inout AppSettings) -> Void) async throws {
        var settings = profileManager.settings
        mutate(&settings)
        try await updateSettings(settings)
    }

    func updatePlaybackPreferences(_ mutate: (inout PlaybackPreferences) -> Void) async throws {
        guard var profile = profileManager.activeProfile else {
            throw ProfileManagerError.noActiveProfile
        }
        mutate(&profile.playbackPreferences)
        try await profileManager.updateProfile(profile)
    }

    // MARK: - TMDB key validation

    func validateTMDBKey(
        _ rawKey: String,
        session: URLSession = .shared
    ) async -> TMDBKeyValidation {
        let baseURL = TMDBClient.resolvedBaseURL(from: profileManager.settings.tmdbBaseURL)
        return await TMDBKeyValidator.validate(
            key: rawKey,
            baseURL: baseURL,
            session: session
        )
    }

    // MARK: - Title details loader

    func makeTitleDetailLoader(for title: Title) -> TitleDetailLoader {
        let tmdb = tmdbClient
        let cinemeta = cinemetaClient
        let box = settingsBox
        let catalogFallback: TitleDetailLoader.CatalogDetailsOperation?
        if BlenderStudioCatalog.film(matching: title) != nil {
            catalogFallback = {
                guard box.settings.blenderStudioEnabled,
                      let film = BlenderStudioCatalog.film(matching: title) else { return nil }
                return BlenderStudioCatalog.details(for: film)
            }
        } else {
            catalogFallback = nil
        }
        return TitleDetailLoader(
            title: title,
            tmdbKeyProvider: { box.settings.tmdbAPIKey },
            tmdbDetails: { tmdbID, kind in
                try await tmdb.titleDetails(tmdbID: tmdbID, kind: kind)
            },
            tmdbResolveExternalID: { imdbID in
                try await tmdb.resolveExternalID(imdbID: imdbID)
            },
            cinemetaDetailsByIMDb: { imdbID, kind in
                try await cinemeta.titleDetails(imdbID: imdbID, kind: kind)
            },
            cinemetaDetailsMatching: { title in
                try await cinemeta.titleDetails(matching: title)
            },
            catalogDetails: catalogFallback
        )
    }

    // MARK: - Sources: Addons & Plugin Repositories

    @discardableResult
    func installAddon(from rawURL: String) async throws -> Addon {
        guard let url = AddonURLNormalizer.manifestURL(from: rawURL) else {
            throw AppContainerError.invalidURL
        }
        var addon = try await stremioClient.fetchManifest(from: url)
        if let existing = profileManager.addons.first(where: { $0.id == addon.id }) {
            addon.isEnabled = existing.isEnabled
            addon.installedAt = existing.installedAt
        }
        addon.updatedAt = Date()
        try await profileManager.upsertAddon(addon)
        return addon
    }

    @discardableResult
    func addPluginRepository(from rawURL: String) async throws -> PluginRepository {
        guard let url = AddonURLNormalizer.normalize(rawURL) else {
            throw AppContainerError.invalidURL
        }
        let repository = PluginRepository(
            name: url.host ?? "Plugin Repository",
            manifestURL: url
        )
        try await profileManager.upsertPluginRepository(repository)
        do {
            try await syncPluginRepository(repository)
        } catch {
            try? await profileManager.removePluginRepository(id: repository.id)
            throw error
        }
        return profileManager.pluginRepositories.first(where: { $0.id == repository.id }) ?? repository
    }

    @discardableResult
    func syncPluginRepository(_ repository: PluginRepository) async throws -> [Plugin] {
        try await pluginRepositoryManager.syncRepository(
            repository,
            into: profileManager
        )
    }

    func removePluginRepository(_ repository: PluginRepository) async {
        for plugin in profileManager.plugins where plugin.repositoryID == repository.id {
            try? await profileManager.removePlugin(id: plugin.id)
            try? FileManager.default.removeItem(
                at: pluginRepositoryManager.cachedScriptURL(for: plugin.id)
            )
        }
        try? await profileManager.removePluginRepository(id: repository.id)
    }

    // MARK: - Tracker configuration

    func configureTrackers(
        traktClientID: String? = nil,
        traktClientSecret: String? = nil,
        simklClientID: String? = nil
    ) {
        if let traktClientID {
            trackerConfiguration.traktClientID = traktClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let traktClientSecret {
            trackerConfiguration.traktClientSecret = traktClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let simklClientID {
            trackerConfiguration.simklClientID = simklClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        Self.saveTrackerConfiguration(trackerConfiguration)
        syncCoordinator = Self.makeSyncCoordinator(configuration: trackerConfiguration)
    }

    private static func loadTrackerConfiguration() -> TrackerClientConfiguration {
        let defaults = UserDefaults.standard
        func infoValue(_ key: String) -> String {
            if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty {
                return value
            }
            return ProcessInfo.processInfo.environment["VESPER_\(key.uppercased())"] ?? ""
        }
        return TrackerClientConfiguration(
            traktClientID: defaults.string(forKey: TrackerClientConfiguration.traktClientIDKey)
                ?? infoValue("TraktClientID"),
            traktClientSecret: defaults.string(forKey: TrackerClientConfiguration.traktClientSecretKey)
                ?? infoValue("TraktClientSecret"),
            simklClientID: defaults.string(forKey: TrackerClientConfiguration.simklClientIDKey)
                ?? infoValue("SimklClientID")
        )
    }

    private static func saveTrackerConfiguration(_ configuration: TrackerClientConfiguration) {
        let defaults = UserDefaults.standard
        defaults.set(configuration.traktClientID, forKey: TrackerClientConfiguration.traktClientIDKey)
        defaults.set(configuration.traktClientSecret, forKey: TrackerClientConfiguration.traktClientSecretKey)
        defaults.set(configuration.simklClientID, forKey: TrackerClientConfiguration.simklClientIDKey)
    }

    private static func makeSyncCoordinator(configuration: TrackerClientConfiguration) -> SyncCoordinator {
        let trakt: TraktClient? = configuration.traktClientID.isEmpty
            ? nil
            : TraktClient(
                clientID: configuration.traktClientID,
                clientSecret: configuration.traktClientSecret
            )
        let simkl: SimklClient? = configuration.simklClientID.isEmpty
            ? nil
            : SimklClient(clientID: configuration.simklClientID)
        return SyncCoordinator(traktClient: trakt, simklClient: simkl)
    }

    var traktClient: TraktClient? { syncCoordinator.traktClient }
    var simklClient: SimklClient? { syncCoordinator.simklClient }

    // MARK: - Streams & playback

    func rankStreams(_ candidates: [Stream]) -> [RankedStream] {
        StreamRanker(networkGuard: p2pGuard).rank(
            candidates: candidates,
            settings: profileManager.settings,
            opensWebPage: webPageLinks.contains
        )
    }

    func playbackDecision(
        for rankedStreams: [RankedStream],
        mode: StreamStartMode? = nil
    ) -> StreamStartOutcome {
        let resolvedMode = mode
            ?? profileManager.activeProfile?.playbackPreferences.streamStartMode
            ?? .picker
        return StreamStartPolicy.decide(
            rankedStreams: rankedStreams,
            streamStartMode: resolvedMode
        )
    }

    /// Creates and starts a `PlayerController`, replacing any active playback.
    func startPlayback(
        title: Title,
        episode: Episode? = nil,
        nextEpisode: Episode? = nil,
        initialStream: RankedStream,
        availableStreams: [RankedStream] = [],
        initialSubtitleChoice: SubtitleChoice? = nil,
        search: StreamSearch? = nil,
        fromBeginning: Bool = false
    ) async {
        let previous = activePlayerController
        let controller = PlayerController(
            title: title,
            episode: episode,
            nextEpisode: nextEpisode,
            initialStream: initialStream,
            availableStreams: availableStreams,
            profileManager: profileManager,
            streamCacheManager: streamCacheManager,
            downloadManager: downloadManager,
            backgroundKeepAlive: backgroundKeepAlive,
            skipSegmentResolver: skipSegmentResolver,
            stremioClient: stremioClient,
            syncCoordinator: syncCoordinator,
            torrentEngine: torrentEngine,
            webPageLinks: webPageLinks,
            playbackLog: playbackLog,
            initialSubtitleChoice: initialSubtitleChoice,
            startsFromBeginning: fromBeginning
        )
        activePlayerController = controller
        if let search { finish(search, for: controller) }
        if let previous, previous !== controller {
            Task { await previous.close() }
        }
        await controller.start()
        let running = await torrentEngine.isRunning()
        handleEngineRunningStateChange(running)
    }

    func dismissActivePlayer() async {
        guard let controller = activePlayerController else { return }
        activePlayerController = nil
        await controller.close()
    }

    /// Plays the next Episode of the current series Title with the same Stream,
    /// or with the highest-ranked allowed one when that has no such Episode.
    /// Returns false when no Stream was found.
    @discardableResult
    func playNextEpisode(from controller: PlayerController) async -> Bool {
        guard let upcoming = controller.nextEpisode else { return false }
        let title = controller.title
        let start = await prepareStreamStart(
            title: title,
            episode: upcoming,
            watching: controller.playedStream,
            mode: .autoPlay
        )
        guard case .autoPlay(let stream, let available) = start.outcome else { return false }
        let following = await followingEpisode(after: upcoming, in: title)
        // The viewer may have closed the player during the search.
        guard activePlayerController === controller else { return true }
        await startPlayback(
            title: title,
            episode: upcoming,
            nextEpisode: following,
            initialStream: stream,
            availableStreams: available,
            initialSubtitleChoice: controller.manualSubtitleChoice,
            search: start.search
        )
        return true
    }

    private func followingEpisode(after episode: Episode, in title: Title) async -> Episode? {
        if let sameSeason = try? await tmdbClient.seasonEpisodes(
            tmdbID: title.tmdbID,
            seasonNumber: episode.seasonNumber
        ), let next = sameSeason.first(where: { $0.episodeNumber == episode.episodeNumber + 1 }) {
            return next
        }
        let nextSeason = episode.seasonNumber + 1
        if let count = title.numberOfSeasons, nextSeason > count { return nil }
        if let episodes = try? await tmdbClient.seasonEpisodes(
            tmdbID: title.tmdbID,
            seasonNumber: nextSeason
        ) {
            return episodes.first
        }
        return nil
    }

    // MARK: - Downloads

    @discardableResult
    func download(stream: Stream, title: Title, episode: Episode? = nil) async throws -> DownloadItem {
        let displayName: String
        if let episode {
            displayName = "\(title.name) · S\(episode.seasonNumber) · E\(episode.episodeNumber) – \(episode.name)"
        } else {
            displayName = title.name
        }
        let titleID = title.id
        let episodeID = episode?.id
        switch stream.source {
        case .torrent:
            return try await downloadManager.enqueueTorrentDownload(
                stream: stream,
                titleID: titleID,
                episodeID: episodeID,
                displayName: displayName
            )
        case .direct(let url):
            if url.isFileURL {
                throw AppContainerError.localFileAlreadyDownloaded
            }
            guard stream.allowsDownload else {
                throw AppContainerError.downloadNotOffered
            }
            return try await downloadManager.enqueueDirectDownload(
                stream: stream,
                titleID: titleID,
                episodeID: episodeID,
                displayName: displayName
            )
        }
    }

    @discardableResult
    func playOfflineDownload(_ item: DownloadItem) async -> Bool {
        guard let localURL = downloadManager.localPlaybackURL(
            titleID: item.titleID,
            episodeID: item.episodeID
        ) else {
            return false
        }

        let resolved = await resolveTitleAndEpisode(for: item)
        let resolvedTitle = resolved.title
        let resolvedEpisode = resolved.episode

        let stream: Stream
        if let local = downloadManager.localStreams(
            for: item.titleID,
            episodeID: item.episodeID
        ).first(where: {
            $0.id == "download:\(item.id)" || $0.providerID == "download:\(item.id)"
        }) {
            stream = local
        } else {
            let metadata = StreamMetadataParser.parse(item.displayName)
            stream = Stream(
                id: "download:\(item.id)",
                title: item.displayName,
                source: .direct(url: localURL),
                providerID: "download:\(item.id)",
                quality: metadata.quality,
                sizeBytes: item.totalBytes > 0 ? item.totalBytes : nil,
                hdrFormat: metadata.hdrFormat,
                codec: metadata.codec,
                audioFormat: metadata.audioFormat
            )
        }

        let ranked = rankStreams([stream])
        guard let initial = ranked.first else { return false }
        await startPlayback(
            title: resolvedTitle,
            episode: resolvedEpisode,
            nextEpisode: nil,
            initialStream: initial,
            availableStreams: ranked
        )
        return true
    }

    // MARK: - Stream Cache maintenance

    func removeStreamCacheEntry(id: String) async {
        await streamCacheManager.removeEntry(id: id)
    }

    func clearStreamCache() async {
        await streamCacheManager.clearAllCache()
        await downloadManager.refresh()
    }

    // MARK: - Backup

    func exportBackup() async throws -> Data {
        try await profileManager.exportBackup()
    }

    func importBackup(_ data: Data) async throws {
        try await profileManager.importBackup(data)
        applyCurrentSettings()
        await applyP2PTrafficPolicyFromSystem()
        await downloadManager.refresh()
    }

    // MARK: - Parsing helpers

    static func tmdbID(from titleID: String) -> Int? {
        let parts = titleID.split(separator: ":")
        if parts.count >= 2, parts[0].lowercased() == "tmdb" {
            return Int(parts[1])
        }
        return nil
    }

    static func parseEpisodeID(_ raw: String) -> (season: Int, episode: Int)? {
        for part in raw.split(separator: ":") {
            let lowered = part.lowercased()
            guard lowered.hasPrefix("s"), let eIndex = lowered.firstIndex(of: "e") else { continue }
            let seasonPart = lowered[lowered.index(after: lowered.startIndex)..<eIndex]
            let episodePart = lowered[lowered.index(after: eIndex)...]
            if let season = Int(seasonPart), let episode = Int(episodePart) {
                return (season, episode)
            }
        }
        return nil
    }

    static func baseTitleName(from displayName: String) -> String {
        if let range = displayName.range(of: " · S") {
            return String(displayName[..<range.lowerBound])
        }
        if let range = displayName.range(of: " – ") {
            return String(displayName[..<range.lowerBound])
        }
        return displayName
    }

    static func episodeName(from displayName: String, fallback: String) -> String {
        if let range = displayName.range(of: " – ") {
            let name = String(displayName[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        return fallback
    }
}
