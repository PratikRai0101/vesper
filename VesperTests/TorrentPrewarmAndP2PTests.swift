import XCTest
@testable import Vesper

private final class MutableSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: P2PNetworkSnapshot

    init(_ snapshot: P2PNetworkSnapshot) {
        self.value = snapshot
    }

    var snapshot: P2PNetworkSnapshot {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}

final class TorrentPrewarmPolicyTests: XCTestCase {
    private let streamAddon = Addon(
        id: "addon.stream",
        name: "Stream Addon",
        manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
        resources: ["stream"],
        types: ["movie"]
    )

    private func guardWith(_ snapshot: P2PNetworkSnapshot) -> P2PNetworkGuard {
        P2PNetworkGuard(snapshotProvider: { snapshot })
    }

    func testPrewarmRequiresEnabledTorrentCapableSource() {
        let guardInstance = guardWith(P2PNetworkSnapshot(isVPNActive: true))

        XCTAssertFalse(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [],
                plugins: []
            )
        )

        var disabledAddon = streamAddon
        disabledAddon.isEnabled = false
        XCTAssertFalse(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [disabledAddon],
                plugins: []
            )
        )

        var catalogOnly = streamAddon
        catalogOnly.resources = ["catalog"]
        XCTAssertFalse(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [catalogOnly],
                plugins: []
            )
        )

        XCTAssertTrue(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [streamAddon],
                plugins: []
            )
        )

        var manifestWithNoResources = streamAddon
        manifestWithNoResources.resources = []
        XCTAssertTrue(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [manifestWithNoResources],
                plugins: []
            )
        )

        let plugin = Plugin(
            id: "plugin.scraper",
            name: "Scraper",
            scriptURL: URL(string: "https://plugins.example.com/scraper.js")!
        )
        XCTAssertTrue(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [],
                plugins: [plugin]
            )
        )
        var disabledPlugin = plugin
        disabledPlugin.isEnabled = false
        XCTAssertFalse(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: AppSettings(),
                guard: guardInstance,
                addons: [],
                plugins: [disabledPlugin]
            )
        )
    }

    func testPrewarmObeysVPNOnlyAndWiFiOnlyGates() {
        let vpnOnly = AppSettings(vpnOnlyP2P: true)
        XCTAssertFalse(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: vpnOnly,
                guard: guardWith(P2PNetworkSnapshot(isVPNActive: false)),
                addons: [streamAddon],
                plugins: []
            )
        )
        XCTAssertTrue(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: vpnOnly,
                guard: guardWith(
                    P2PNetworkSnapshot(isVPNActive: true, activeVPNInterfaces: ["utun4"])
                ),
                addons: [streamAddon],
                plugins: []
            )
        )

        let wifiOnly = AppSettings(wifiOnlyP2P: true)
        XCTAssertFalse(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: wifiOnly,
                guard: guardWith(
                    P2PNetworkSnapshot(isConnected: true, isCellular: true, isWiFi: false)
                ),
                addons: [streamAddon],
                plugins: []
            )
        )
        XCTAssertTrue(
            TorrentPrewarmPolicy.shouldPrewarm(
                settings: wifiOnly,
                guard: guardWith(
                    P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true)
                ),
                addons: [streamAddon],
                plugins: []
            )
        )
    }
}

@MainActor
final class AppContainerP2PGatingTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() async throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = try TorrentTestSupport.makeTemporaryDirectory(label)
        temporaryDirectories.append(directory)
        return directory
    }

    private func waitUntil(
        timeout: TimeInterval = 2.0,
        _ condition: @escaping @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    private func prepareStore(
        settings: AppSettings,
        addonEnabled: Bool
    ) async throws -> URL {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        let store = LocalStore(baseDirectory: storeDirectory)
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()
        if addonEnabled {
            try await manager.upsertAddon(
                Addon(
                    id: "addon.stream",
                    name: "Stream Addon",
                    manifestURL: URL(string: "https://addon.example.com/manifest.json")!,
                    resources: ["stream"],
                    types: ["movie"]
                )
            )
        }
        try await manager.updateSettings(settings)
        return storeDirectory
    }

    private func makeContainer(
        storeDirectory: URL,
        engine: FakeTorrentEngine,
        guardInstance: P2PNetworkGuard,
        observer: NetworkPathObserver? = nil,
        pollInterval: TimeInterval = 2.0
    ) async throws -> AppContainer {
        let container = AppContainer(
            localStore: LocalStore(baseDirectory: storeDirectory),
            torrentEngine: engine,
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            p2pGuard: guardInstance,
            downloadsDirectory: try makeDirectory("downloads"),
            cacheDirectory: try makeDirectory("cache"),
            networkPathObserver: observer ?? NetworkPathObserver(watchesSystemPath: false),
            p2pPollInterval: pollInterval
        )
        await container.bootstrap()
        return container
    }

    func testVPNOnlyWithoutVPNBlocksPrewarmAndSetsEngineDisallowed() async throws {
        let store = try await prepareStore(
            settings: AppSettings(vpnOnlyP2P: true),
            addonEnabled: true
        )
        let engine = FakeTorrentEngine()
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true, isVPNActive: false)
        })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )

        let allowedCalls = await engine.p2pAllowedCalls
        XCTAssertEqual(allowedCalls, [false], "bootstrap must block P2P before anything can start")
        let prewarmed = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertFalse(prewarmed)
        let startCount = await engine.startCount
        let running = await engine.isRunning()
        XCTAssertEqual(startCount, 0, "VPN-only without VPN must not start the engine or DHT")
        XCTAssertFalse(running)
        XCTAssertFalse(container.isP2PPollingActive)
    }

    func testLaunchAndNetworkChangesDoNotStartTheEngine() async throws {
        let store = try await prepareStore(settings: AppSettings(), addonEnabled: true)
        let engine = FakeTorrentEngine()
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: P2PNetworkGuard(snapshotProvider: {
                P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true)
            }),
            observer: observer
        )
        observer.simulatePathChange(isSatisfied: true)
        await container.handleAppBecameActive()
        try? await Task.sleep(nanoseconds: 500_000_000)

        let startCount = await engine.startCount
        XCTAssertEqual(startCount, 0, "a running engine keeps the radio busy while nobody watches")
        let warmedUp = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(warmedUp)
    }

    func testVPNOnlyWithVPNWarmsUpAndStartsSlowPoll() async throws {
        let store = try await prepareStore(
            settings: AppSettings(vpnOnlyP2P: true),
            addonEnabled: true
        )
        let engine = FakeTorrentEngine()
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: true,
                activeVPNInterfaces: ["utun4"]
            )
        })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )
        let started = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(started)
        let running = await engine.isRunning()
        XCTAssertTrue(running)
        XCTAssertTrue(container.isP2PPollingActive)
    }

    func testPrewarmSkippedWithoutTorrentCapableSource() async throws {
        let store = try await prepareStore(settings: AppSettings(), addonEnabled: false)
        let engine = FakeTorrentEngine()
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isVPNActive: true, activeVPNInterfaces: ["utun4"])
        })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )
        try? await Task.sleep(nanoseconds: 500_000_000)
        let startCount = await engine.startCount
        XCTAssertEqual(startCount, 0)
        let prewarmed = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertFalse(prewarmed)
        XCTAssertFalse(container.isP2PPollingActive)
    }

    func testWiFiOnlyOnCellularBlocksPrewarm() async throws {
        let store = try await prepareStore(
            settings: AppSettings(wifiOnlyP2P: true),
            addonEnabled: true
        )
        let engine = FakeTorrentEngine()
        let box = MutableSnapshotBox(
            P2PNetworkSnapshot(isConnected: true, isCellular: true, isWiFi: false)
        )
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )
        let allowedCalls = await engine.p2pAllowedCalls
        XCTAssertEqual(allowedCalls, [false])
        try? await Task.sleep(nanoseconds: 500_000_000)
        let startCount = await engine.startCount
        XCTAssertEqual(startCount, 0)
        XCTAssertFalse(container.isP2PPollingActive)
    }

    func testSlowPollDetectsVPNDropAndNetworkChangeReAllows() async throws {
        let store = try await prepareStore(settings: AppSettings(), addonEnabled: true)
        let engine = FakeTorrentEngine()
        let box = MutableSnapshotBox(
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: true,
                activeVPNInterfaces: ["utun4"]
            )
        )
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance,
            observer: observer,
            pollInterval: 0.02
        )
        let prewarmed = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(prewarmed)

        try await container.updateSettings { $0.vpnOnlyP2P = true }
        let pollActive = await waitUntil { container.isP2PPollingActive }
        XCTAssertTrue(pollActive)

        // VPN drops without any settings or path notification.
        box.snapshot = P2PNetworkSnapshot(
            isConnected: true,
            isCellular: false,
            isWiFi: true,
            isVPNActive: false
        )
        let stopped = await waitUntil(timeout: 1.5) { await engine.stopCount >= 1 }
        XCTAssertTrue(stopped, "slow poll must notice the VPN drop and stop the engine")
        let running = await engine.isRunning()
        XCTAssertFalse(running)
        let callsAfterDrop = await engine.p2pAllowedCalls
        XCTAssertEqual(callsAfterDrop.last, false)
        XCTAssertFalse(container.isP2PPollingActive)

        // When P2P becomes allowed again, playback/lazy start must work at once.
        box.snapshot = P2PNetworkSnapshot(
            isConnected: true,
            isCellular: false,
            isWiFi: true,
            isVPNActive: true,
            activeVPNInterfaces: ["utun4"]
        )
        observer.simulatePathChange(isSatisfied: true)
        let allowedAgain = await waitUntil { await engine.p2pAllowedCalls.last == true }
        XCTAssertTrue(allowedAgain)
        let port = try await container.torrentEngine.start()
        XCTAssertGreaterThan(port, 0)
    }

    func testNetworkPathObserverAppliesPolicyImmediatelyWithoutPolling() async throws {
        let store = try await prepareStore(
            settings: AppSettings(vpnOnlyP2P: true),
            addonEnabled: true
        )
        let engine = FakeTorrentEngine()
        let box = MutableSnapshotBox(
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: true,
                activeVPNInterfaces: ["utun4"]
            )
        )
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance,
            observer: observer,
            pollInterval: 60.0
        )
        let prewarmed = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(prewarmed)

        box.snapshot = P2PNetworkSnapshot(
            isConnected: false,
            isCellular: false,
            isWiFi: false,
            isVPNActive: false
        )
        observer.simulatePathChange(isSatisfied: false)
        let stopped = await waitUntil(timeout: 0.5) { await engine.stopCount >= 1 }
        XCTAssertTrue(stopped, "network change must re-evaluate P2P policy immediately")
        let running = await engine.isRunning()
        XCTAssertFalse(running)

        box.snapshot = P2PNetworkSnapshot(
            isConnected: true,
            isCellular: false,
            isWiFi: true,
            isVPNActive: true,
            activeVPNInterfaces: ["utun4"]
        )
        observer.simulatePathChange(isSatisfied: true)
        let allowedAgain = await waitUntil { await engine.p2pAllowedCalls.last == true }
        XCTAssertTrue(allowedAgain)
        let restarted = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(restarted)
    }

    func testStrictSettingChangeStopsAndReAllowsRunningEngine() async throws {
        let store = try await prepareStore(settings: AppSettings(), addonEnabled: true)
        let engine = FakeTorrentEngine()
        let box = MutableSnapshotBox(
            P2PNetworkSnapshot(
                isConnected: true,
                isCellular: false,
                isWiFi: true,
                isVPNActive: false
            )
        )
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )
        let prewarmed = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(prewarmed)
        XCTAssertFalse(container.isP2PPollingActive, "no strict setting, no slow poll")

        try await container.updateSettings { $0.vpnOnlyP2P = true }
        let stopped = await waitUntil { await engine.stopCount >= 1 }
        XCTAssertTrue(stopped, "enabling VPN-only without a VPN must stop the engine")
        let runningAfterBlock = await engine.isRunning()
        XCTAssertFalse(runningAfterBlock)
        XCTAssertFalse(container.isP2PPollingActive)

        try await container.updateSettings { $0.vpnOnlyP2P = false }
        let allowedAgain = await waitUntil { await engine.p2pAllowedCalls.last == true }
        XCTAssertTrue(allowedAgain)
        let restarted = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(restarted)
    }

    func testPollIsOnlyActiveWhileStrictSettingOnAndEngineRunning() async throws {
        let store = try await prepareStore(
            settings: AppSettings(wifiOnlyP2P: true),
            addonEnabled: true
        )
        let engine = FakeTorrentEngine()
        let box = MutableSnapshotBox(
            P2PNetworkSnapshot(isConnected: true, isCellular: true, isWiFi: false)
        )
        let observer = NetworkPathObserver(watchesSystemPath: false)
        let guardInstance = P2PNetworkGuard(snapshotProvider: { box.snapshot })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance,
            observer: observer,
            pollInterval: 0.02
        )
        XCTAssertFalse(container.isP2PPollingActive, "engine is not running")

        box.snapshot = P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true)
        observer.simulatePathChange(isSatisfied: true)
        let allowed = await waitUntil { await engine.p2pAllowedCalls.last == true }
        XCTAssertTrue(allowed)
        let started = await container.prewarmTorrentEngineIfAllowed()
        XCTAssertTrue(started)
        let polling = await waitUntil { container.isP2PPollingActive }
        XCTAssertTrue(polling)

        try await container.updateSettings { $0.wifiOnlyP2P = false }
        let pollingStopped = await waitUntil { !container.isP2PPollingActive }
        XCTAssertTrue(pollingStopped, "no strict setting must stop the slow poll")
        let stillRunning = await engine.isRunning()
        XCTAssertTrue(stillRunning)

        await engine.stop()
        let stoppedPolling = await waitUntil { !container.isP2PPollingActive }
        XCTAssertTrue(stoppedPolling)
    }

    func testForegroundHealthCheckRestartsDeadEngineAndResumesDownloads() async throws {
        let store = try await prepareStore(settings: AppSettings(), addonEnabled: true)
        let engine = FakeTorrentEngine()
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true, isVPNActive: false)
        })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )
        let hash = String(repeating: "c", count: 40)
        let item = try await container.downloadManager.enqueueTorrentDownload(
            magnetURI: "magnet:?xt=urn:btih:\(hash)",
            infoHash: hash,
            titleID: "tmdb:70",
            displayName: "Movie"
        )
        XCTAssertEqual(item.state, .downloading)

        await engine.simulateRestartPreservingTorrents()
        let restored = try requireValue(await engine.list().first)
        XCTAssertEqual(restored.id, 2)
        XCTAssertTrue(restored.paused)
        await engine.enqueueHealthResults([.restarted])

        await container.handleAppBecameActive()

        let healthCalls = await engine.healthCheckCalls
        XCTAssertGreaterThanOrEqual(healthCalls, 1)
        let resumed = await engine.resumedTorrentIDs
        XCTAssertEqual(resumed, [restored.id], "downloading items must resume after a restart")
        let status = try requireValue(await engine.currentStatus(id: restored.id))
        XCTAssertFalse(status.paused)
        XCTAssertEqual(
            container.downloadManager.downloads.first { $0.id == item.id }?.state,
            .downloading
        )
    }

    func testForegroundHealthCheckNeverStartsStoppedEngine() async throws {
        let store = try await prepareStore(settings: AppSettings(), addonEnabled: false)
        let engine = FakeTorrentEngine()
        let guardInstance = P2PNetworkGuard(snapshotProvider: {
            P2PNetworkSnapshot(isConnected: true, isCellular: false, isWiFi: true, isVPNActive: false)
        })
        let container = try await makeContainer(
            storeDirectory: store,
            engine: engine,
            guardInstance: guardInstance
        )

        await container.handleAppBecameActive()

        let healthCalls = await engine.healthCheckCalls
        let startCount = await engine.startCount
        let running = await engine.isRunning()
        XCTAssertEqual(healthCalls, 1)
        XCTAssertEqual(startCount, 0, "foreground health check must not start a stopped engine")
        XCTAssertFalse(running)
    }
}
