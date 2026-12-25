import XCTest
@testable import Vesper

private actor ProbeRecorder {
    private(set) var ports: [UInt16] = []
    private let result: Bool
    private let delayNanoseconds: UInt64

    init(result: Bool, delayNanoseconds: UInt64 = 0) {
        self.result = result
        self.delayNanoseconds = delayNanoseconds
    }

    var count: Int { ports.count }

    func probe(_ port: UInt16) async -> Bool {
        ports.append(port)
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return result
    }
}

private actor GatedProbe {
    private(set) var calls = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private let result: Bool

    init(result: Bool = false) {
        self.result = result
    }

    func probe(_ port: UInt16) async -> Bool {
        calls += 1
        if !isOpen {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        return result
    }

    func openGate() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private final class RunningStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []

    func append(_ value: Bool) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    func snapshot() -> [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    func count(of value: Bool) -> Int {
        snapshot().filter { $0 == value }.count
    }
}

final class TorrentEngineHealthTests: XCTestCase {
    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @escaping () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await condition()
    }

    private func makeEngine(
        directory: URL,
        probe: @escaping TorrentEngine.HealthProbe,
        retryDelay: TimeInterval = 0.01,
        idleStopDelay: TimeInterval = 90
    ) -> TorrentEngine {
        TorrentEngine(
            config: TorrentEngineConfig(
                downloadDir: directory.path,
                bindPort: 0,
                listenPort: 0,
                disableDht: true,
                disableTrackers: true,
                ipv4Only: true,
                peerLimit: 8,
                concurrentInitLimit: 2
            ),
            healthProbe: probe,
            healthProbeRetryDelay: retryDelay,
            idleStopDelay: idleStopDelay
        )
    }

    // MARK: - Idle stop

    func testAnUnusedEngineStopsAndStartsAgainWhenNeeded() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("IdleStop")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = makeEngine(directory: directory, probe: { _ in true }, idleStopDelay: 0.3)
        let idleStops = RunningStateBox()
        await engine.observeIdleStop { idleStops.append(false) }
        _ = try await engine.start()

        let stopped = await waitUntil { await !engine.isRunning() }

        XCTAssertTrue(stopped, "an engine nobody uses keeps the radio awake")
        let reported = await waitUntil { idleStops.count(of: false) == 1 }
        XCTAssertTrue(reported)
        let torrents = try await engine.list()
        XCTAssertTrue(torrents.isEmpty)
        let running = await engine.isRunning()
        XCTAssertTrue(running, "the next operation starts it again")
        await engine.stop()
        XCTAssertEqual(idleStops.count(of: false), 1, "a requested stop is not an idle stop")
    }

    func testAnEngineInUseKeepsRunning() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("IdleStopInUse")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = makeEngine(directory: directory, probe: { _ in true }, idleStopDelay: 0.5)
        _ = try await engine.start()

        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(100))
            _ = try await engine.list()
        }

        let running = await engine.isRunning()
        XCTAssertTrue(running)
        await engine.stop()
    }

    func testAnActiveTorrentKeepsTheEngineRunningUntilItIsPaused() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("IdleStopActive")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = makeEngine(directory: directory, probe: { _ in true }, idleStopDelay: 0.3)
        let pieces = String(repeating: "0", count: 20)
        let torrent = try await engine.addTorrentBytes(
            Data("d4:infod6:lengthi4e4:name8:test.mkv12:piece lengthi16384e6:pieces20:\(pieces)ee".utf8),
            outputDirectory: directory.path,
            paused: false
        )

        try await Task.sleep(for: .seconds(1.2))
        let running = await engine.isRunning()
        XCTAssertTrue(running, "a Stream or Download in progress must not be cut off")

        try await engine.pause(torrentID: torrent.id)
        let stopped = await waitUntil { await !engine.isRunning() }
        XCTAssertTrue(stopped)
    }

    func testEnsureEngineHealthyNeverStartsStoppedEngine() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("HealthStopped")
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = ProbeRecorder(result: true)
        let engine = makeEngine(directory: directory, probe: { await probe.probe($0) })

        let health = await engine.ensureEngineHealthy()

        XCTAssertEqual(health, .notRunning)
        let probeCount = await probe.count
        XCTAssertEqual(probeCount, 0, "a stopped engine must not be probed or started")
        let running = await engine.isRunning()
        XCTAssertFalse(running)
        await engine.stop()
    }

    func testEnsureEngineHealthyDoesNotProbeOrStartWhenTrafficDisallowed() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("HealthDisallowed")
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = ProbeRecorder(result: true)
        let engine = makeEngine(directory: directory, probe: { await probe.probe($0) })
        await engine.setP2PTrafficAllowed(false)

        let health = await engine.ensureEngineHealthy()

        XCTAssertEqual(health, .disallowed)
        let probeCount = await probe.count
        XCTAssertEqual(probeCount, 0)
        let running = await engine.isRunning()
        XCTAssertFalse(running)
        await engine.stop()
    }

    func testEnsureEngineHealthyProbesRunningServerAndReportsHealthy() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("HealthAlive")
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = ProbeRecorder(result: true)
        let engine = makeEngine(directory: directory, probe: { await probe.probe($0) })
        let states = RunningStateBox()
        await engine.observeRunningState { states.append($0) }
        let port = try await engine.start()

        let health = await engine.ensureEngineHealthy()

        XCTAssertEqual(health, .healthy)
        let probeCount = await probe.count
        let probedPorts = await probe.ports
        XCTAssertEqual(probeCount, 1)
        XCTAssertEqual(probedPorts, [port])
        XCTAssertEqual(states.snapshot(), [false, true], "a healthy check must not restart")
        let running = await engine.isRunning()
        XCTAssertTrue(running)
        await engine.stop()
    }

    func testEnsureEngineHealthyRestartsWithOneRetryWhenServerIsDead() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("HealthDead")
        defer { try? FileManager.default.removeItem(at: directory) }
        let probe = ProbeRecorder(result: false)
        let engine = makeEngine(directory: directory, probe: { await probe.probe($0) })
        let states = RunningStateBox()
        await engine.observeRunningState { states.append($0) }
        let port = try await engine.start()

        let health = await engine.ensureEngineHealthy()

        XCTAssertEqual(health, .restarted)
        let probeCount = await probe.count
        let probedPorts = await probe.ports
        XCTAssertEqual(probeCount, 2, "one initial probe plus exactly one retry")
        XCTAssertEqual(probedPorts, [port, port])
        XCTAssertEqual(
            states.snapshot(),
            [false, true, false, true],
            "the dead server must stop and start the engine once"
        )
        let running = await engine.isRunning()
        XCTAssertTrue(running)
        await engine.stop()
    }

    func testEnsureEngineHealthyIsSingleFlightUnderConcurrency() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("HealthSingleFlight")
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = GatedProbe(result: false)
        let engine = makeEngine(
            directory: directory,
            probe: { await gate.probe($0) },
            retryDelay: 0.01
        )
        let states = RunningStateBox()
        await engine.observeRunningState { states.append($0) }
        _ = try await engine.start()

        let first = Task { await engine.ensureEngineHealthy() }
        let entered = await waitUntil { await gate.calls >= 1 }
        XCTAssertTrue(entered)

        var others: [Task<TorrentEngineHealth, Never>] = []
        for _ in 0..<6 {
            others.append(Task { await engine.ensureEngineHealthy() })
        }
        // Give the concurrent callers time to join the in-flight check.
        try? await Task.sleep(nanoseconds: 150_000_000)
        await gate.openGate()

        let firstResult = await first.value
        XCTAssertEqual(firstResult, .restarted)
        for task in others {
            let result = await task.value
            XCTAssertEqual(result, .restarted)
        }
        let calls = await gate.calls
        XCTAssertEqual(calls, 2, "all callers must share one check with one retry")
        XCTAssertEqual(states.count(of: false), 2, "initial state plus one stop")
        XCTAssertEqual(states.count(of: true), 2, "one start plus one restart")
        let running = await engine.isRunning()
        XCTAssertTrue(running)
        await engine.stop()
    }

    func testEnsureEngineHealthyAbortsWhenTrafficIsDisallowedDuringProbe() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("HealthDisallowedMidProbe")
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = GatedProbe(result: false)
        let engine = makeEngine(
            directory: directory,
            probe: { await gate.probe($0) },
            retryDelay: 0.01
        )
        let states = RunningStateBox()
        await engine.observeRunningState { states.append($0) }
        _ = try await engine.start()

        let check = Task { await engine.ensureEngineHealthy() }
        let entered = await waitUntil { await gate.calls >= 1 }
        XCTAssertTrue(entered)
        await engine.setP2PTrafficAllowed(false)
        await gate.openGate()

        let result = await check.value
        XCTAssertEqual(result, .disallowed)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1, "no retry once traffic is disallowed")
        XCTAssertEqual(states.count(of: true), 1, "the engine must never be started again")
        let running = await engine.isRunning()
        XCTAssertFalse(running)
        await engine.stop()
    }

    func testDefaultProbeAcceptsAnyHTTPResponseAndRejectsClosedPort() async throws {
        let responding = try LoopbackHTTPServer { connection, _ in
            LoopbackHTTPServer.respond(status: "404 Not Found", body: Data("missing".utf8), on: connection)
        }
        defer { responding.stop() }
        XCTAssertGreaterThan(responding.port, 0)
        let answered = await TorrentEngine.probeLoopbackHTTPServer(port: responding.port, timeout: 1.0)
        XCTAssertTrue(answered, "any HTTP response, even 404, proves the local server is alive")

        let closed = try LoopbackHTTPServer { connection, _ in
            connection.cancel()
        }
        let closedPort = closed.port
        closed.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let refused = await TorrentEngine.probeLoopbackHTTPServer(port: closedPort, timeout: 0.5)
        XCTAssertFalse(refused, "a closed port must be reported as dead")
    }

    func testDefaultProbeTimesOutAgainstSilentServer() async throws {
        let silent = try LoopbackHTTPServer { connection, _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
                LoopbackHTTPServer.respond(status: "200 OK", on: connection)
            }
        }
        defer { silent.stop() }
        let started = Date()
        let alive = await TorrentEngine.probeLoopbackHTTPServer(port: silent.port, timeout: 0.25)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertFalse(alive, "a server that never sends headers is not alive in time")
        XCTAssertLessThan(elapsed, 1.0, "the probe must respect its short timeout")
    }
}
