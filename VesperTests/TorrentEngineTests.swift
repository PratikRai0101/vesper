import XCTest
@testable import Vesper

final class TorrentEngineTests: XCTestCase {
    private func files(_ specs: [(Int, String, Int64, Bool)]) -> [TorrentFile] {
        specs.map { TorrentFile(index: $0.0, name: $0.1, length: $0.2, included: $0.3) }
    }

    func testPrimaryVideoFileRespectsValidPreferredIndexFirst() {
        let engine = TorrentEngine()
        let list = files([
            (0, "movie.1080p.mkv", 4_000_000_000, true),
            (1, "movie.2160p.mkv", 12_000_000_000, true),
            (2, "sample.mkv", 50_000_000, true),
            (3, "notes.txt", 1_000, true)
        ])

        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: list, preferredIndex: 0, preferredFileName: nil),
            0
        )
        // An explicit sample index is still respected when it is a valid video.
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: list, preferredIndex: 2, preferredFileName: nil),
            2
        )
        // Invalid or non-video preferred indexes fall through.
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: list, preferredIndex: 3, preferredFileName: nil),
            1
        )
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: list, preferredIndex: 99, preferredFileName: nil),
            1
        )
    }

    func testPrimaryVideoFileMatchesPreferredFileNameThenLargestNonSample() {
        let engine = TorrentEngine()
        let list = files([
            (0, "Show.S01E01.720p.mkv", 1_000_000_000, true),
            (1, "Show.S01E01.1080p.mkv", 2_000_000_000, true),
            (2, "Show.S01E01.2160p.mkv", 8_000_000_000, true),
            (3, "Show.S01E01.sample.mkv", 40_000_000, true),
            (4, "Trailer.mp4", 80_000_000, true),
            (5, "readme.nfo", 2_000, true)
        ])

        XCTAssertEqual(
            engine.selectPrimaryVideoFile(
                from: list,
                preferredIndex: nil,
                preferredFileName: "Show.S01E01.720p.mkv"
            ),
            0
        )
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(
                from: list,
                preferredIndex: nil,
                preferredFileName: "movie/Show.S01E01.1080p.mkv"
            ),
            1
        )
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(
                from: list,
                preferredIndex: nil,
                preferredFileName: "nonexistent.mp4"
            ),
            2
        )
        // No preference: largest non-sample video wins.
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: list, preferredIndex: nil, preferredFileName: nil),
            2
        )
    }

    func testPrimaryVideoFileFallsBackToSampleOnlyWhenItIsTheOnlyVideo() {
        let engine = TorrentEngine()
        let onlySample = files([
            (0, "readme.txt", 500, true),
            (1, "Sample.mp4", 25_000_000, true),
            (2, "trailer.webm", 10_000_000, true)
        ])
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: onlySample, preferredIndex: nil, preferredFileName: nil),
            1,
            "Largest sample/trailer should be used when no normal video exists"
        )

        let noVideo = files([
            (0, "readme.txt", 500, true),
            (1, "cover.jpg", 50_000, true)
        ])
        XCTAssertNil(
            engine.selectPrimaryVideoFile(from: noVideo, preferredIndex: nil, preferredFileName: nil)
        )

        let allExtensions = files([
            (0, "a.ts", 100, true),
            (1, "b.mkv", 200, true),
            (2, "c.mp4", 300, true),
            (3, "d.m4v", 400, true),
            (4, "e.mov", 500, true),
            (5, "f.avi", 600, true),
            (6, "g.webm", 700, true)
        ])
        XCTAssertEqual(
            engine.selectPrimaryVideoFile(from: allExtensions, preferredIndex: nil, preferredFileName: nil),
            6
        )
    }

    func testStatusJSONDecodesPeerCountsAndDefaultsMissingOnesToZero() throws {
        let json = """
        {
          "id": 7,
          "infoHash": "0123456789abcdef0123456789abcdef01234567",
          "name": "Example",
          "state": "live",
          "paused": false,
          "finished": false,
          "progressBytes": 1024,
          "totalBytes": 4096,
          "uploadedBytes": 0,
          "downloadSpeedBps": 512,
          "uploadSpeedBps": 64,
          "livePeers": 5,
          "seenPeers": 19,
          "error": null,
          "outputFolder": "/tmp",
          "files": [{"index":0,"name":"video.mkv","length":4096,"included":true}]
        }
        """
        let decoded = try JSONDecoder().decode(TorrentStatus.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.livePeers, 5)
        XCTAssertEqual(decoded.seenPeers, 19)
        XCTAssertEqual(decoded.files.first?.name, "video.mkv")

        let legacy = """
        {
          "id": 1,
          "infoHash": "aa",
          "state": "paused",
          "paused": true,
          "finished": false,
          "progressBytes": 0,
          "totalBytes": 0,
          "uploadedBytes": 0,
          "downloadSpeedBps": 0,
          "uploadSpeedBps": 0,
          "error": null,
          "outputFolder": "/tmp",
          "files": []
        }
        """
        let legacyDecoded = try JSONDecoder().decode(TorrentStatus.self, from: Data(legacy.utf8))
        XCTAssertEqual(legacyDecoded.livePeers, 0)
        XCTAssertEqual(legacyDecoded.seenPeers, 0)
    }

    func testLiveFFIAddsTorrentAndDecodesPeerCounts() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("TorrentEngineFFI")
        defer { try? FileManager.default.removeItem(at: directory) }

        let engine = TorrentEngine(
            config: TorrentEngineConfig(
                downloadDir: directory.path,
                bindPort: 0,
                listenPort: 0,
                disableDht: true,
                disableTrackers: true,
                ipv4Only: true,
                peerLimit: 8,
                concurrentInitLimit: 2
            )
        )

        let port = try await engine.httpPort()
        XCTAssertGreaterThan(port, 0)

        // Minimal valid bencoded single-file torrent ("test.mkv", 4 bytes).
        let pieces = String(repeating: "0", count: 20)
        let torrentJSON = "d4:infod6:lengthi4e4:name8:test.mkv12:piece lengthi16384e6:pieces20:\(pieces)ee"
        let status = try await engine.addTorrentBytes(
            Data(torrentJSON.utf8),
            outputDirectory: directory.path,
            paused: true
        )
        XCTAssertEqual(status.files.count, 1)
        XCTAssertEqual(status.files.first?.name, "test.mkv")
        XCTAssertEqual(status.files.first?.length, 4)
        XCTAssertTrue(status.paused)
        XCTAssertEqual(status.livePeers, 0)
        XCTAssertEqual(status.seenPeers, 0)

        let listed = try await engine.list()
        XCTAssertEqual(listed.map(\.id), [status.id])
        XCTAssertEqual(listed.first?.livePeers, 0)
        XCTAssertEqual(listed.first?.seenPeers, 0)

        let streamURL = try await engine.streamURL(torrentID: status.id, fileIndex: 0)
        XCTAssertEqual(
            streamURL.absoluteString,
            "http://127.0.0.1:\(port)/torrents/\(status.id)/stream/0"
        )

        let refreshed = try await engine.status(torrentID: status.id)
        XCTAssertEqual(refreshed.infoHash, status.infoHash)
        XCTAssertEqual(refreshed.livePeers, 0)
        XCTAssertEqual(refreshed.seenPeers, 0)

        try await engine.resume(torrentID: status.id)
        try await engine.pause(torrentID: status.id)
        try await engine.remove(torrentID: status.id, deleteFiles: true)
        let afterRemoval = try await engine.list()
        XCTAssertTrue(afterRemoval.isEmpty)

        await engine.stop()
    }

    func testTorrentEngineConfigDefaultsFavorFastSwarmRampUp() {
        let config = TorrentEngineConfig.default
        XCTAssertEqual(config.peerLimit, 80)
        XCTAssertEqual(config.concurrentInitLimit, 6)
    }

    func testLiveFFISelectOnlyFileFocusesOneFileAndRejectsInvalidInputs() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("TorrentEngineSelectOnly")
        defer { try? FileManager.default.removeItem(at: directory) }

        let engine = TorrentEngine(
            config: TorrentEngineConfig(
                downloadDir: directory.path,
                bindPort: 0,
                listenPort: 0,
                disableDht: true,
                disableTrackers: true,
                ipv4Only: true,
                peerLimit: 8,
                concurrentInitLimit: 2
            )
        )

        // Minimal valid bencoded two-file torrent ("Show.S1/a.mkv", "Show.S1/b.mkv").
        let pieces = String(repeating: "0", count: 20)
        let torrentJSON = "d4:infod5:filesld6:lengthi4e4:pathl5:a.mkveed6:lengthi6e4:pathl5:b.mkveee4:name7:Show.S112:piece lengthi16384e6:pieces20:\(pieces)ee"
        let added = try await engine.addTorrentBytes(
            Data(torrentJSON.utf8),
            outputDirectory: directory.path,
            paused: false
        )
        XCTAssertEqual(added.files.count, 2)
        XCTAssertTrue(added.files.allSatisfy(\.included))
        let secondIndex = try XCTUnwrap(added.files.first(where: { $0.name.hasSuffix("b.mkv") })).index

        // Calling right after add must succeed even while librqbit finishes
        // its initial check.
        try await engine.selectOnlyFile(torrentID: added.id, fileIndex: secondIndex)
        let focused = try await engine.status(torrentID: added.id)
        XCTAssertEqual(focused.files.filter(\.included).map(\.index), [secondIndex])

        // Out-of-range file index fails cleanly without panicking.
        do {
            try await engine.selectOnlyFile(torrentID: added.id, fileIndex: 99)
            XCTFail("Out-of-range file index must throw")
        } catch let error as TorrentEngineError {
            guard case .operationFailed(let message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("out of range"), message)
        }

        // Unknown torrent ID fails cleanly without panicking.
        do {
            try await engine.selectOnlyFile(torrentID: 9999, fileIndex: 0)
            XCTFail("Missing torrent must throw")
        } catch let error as TorrentEngineError {
            guard case .operationFailed = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        // The engine remains usable after rejected calls.
        let status = try await engine.status(torrentID: added.id)
        XCTAssertEqual(status.files.count, 2)
        await engine.stop()
    }
    func testP2PTrafficGatingRefusesStartsStopsRunningEngineAndAllowsLazyRestart() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("TorrentEngineP2PGate")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = TorrentEngine(
            config: TorrentEngineConfig(
                downloadDir: directory.path,
                bindPort: 0,
                listenPort: 0,
                disableDht: true,
                disableTrackers: true,
                ipv4Only: true,
                peerLimit: 8,
                concurrentInitLimit: 2
            )
        )

        await engine.setP2PTrafficAllowed(false)
        let initiallyRunning = await engine.isRunning()
        XCTAssertFalse(initiallyRunning)

        do {
            _ = try await engine.start()
            XCTFail("start must be refused while P2P traffic is disallowed")
        } catch let error as TorrentEngineError {
            XCTAssertEqual(error, .p2pTrafficDisallowed)
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("P2P"))
        }

        do {
            _ = try await engine.httpPort()
            XCTFail("httpPort must be refused while P2P traffic is disallowed")
        } catch let error as TorrentEngineError {
            XCTAssertEqual(error, .p2pTrafficDisallowed)
        }

        do {
            _ = try await engine.list()
            XCTFail("lazy calls must be refused while P2P traffic is disallowed")
        } catch let error as TorrentEngineError {
            XCTAssertEqual(error, .p2pTrafficDisallowed)
        }

        let emptyRanges = try await engine.cachedRanges(torrentID: 9999, fileIndex: 0)
        XCTAssertTrue(emptyRanges.isEmpty)

        await engine.setP2PTrafficAllowed(true)
        let port = try await engine.httpPort()
        XCTAssertGreaterThan(port, 0)
        let runningAfterAllow = await engine.isRunning()
        XCTAssertTrue(runningAfterAllow)

        let pieces = String(repeating: "0", count: 20)
        let torrentJSON = "d4:infod6:lengthi4e4:name8:test.mkv12:piece lengthi16384e6:pieces20:\(pieces)ee"
        let status = try await engine.addTorrentBytes(
            Data(torrentJSON.utf8),
            outputDirectory: directory.path,
            paused: true
        )

        await engine.setP2PTrafficAllowed(false)
        let runningAfterBlock = await engine.isRunning()
        XCTAssertFalse(runningAfterBlock, "withdrawing permission must stop the warm engine")
        do {
            _ = try await engine.status(torrentID: status.id)
            XCTFail("status must fail after P2P is disallowed")
        } catch let error as TorrentEngineError {
            XCTAssertEqual(error, .p2pTrafficDisallowed)
        }
        let blockedRanges = try await engine.cachedRanges(torrentID: status.id, fileIndex: 0)
        XCTAssertTrue(blockedRanges.isEmpty)

        // Allowing again permits lazy start on the next call.
        await engine.setP2PTrafficAllowed(true)
        let restarted = try await engine.list()
        XCTAssertTrue(restarted.isEmpty)
        let runningAgain = await engine.isRunning()
        XCTAssertTrue(runningAgain)
        await engine.stop()
        let stopped = await engine.isRunning()
        XCTAssertFalse(stopped)
    }

    func testWithdrawingP2PWhileStartIsInFlightEndsStopped() async throws {
        let directory = try TorrentTestSupport.makeTemporaryDirectory("TorrentEngineP2PRace")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = TorrentEngine(
            config: TorrentEngineConfig(
                downloadDir: directory.path,
                bindPort: 0,
                listenPort: 0,
                disableDht: true,
                disableTrackers: true,
                ipv4Only: true
            )
        )
        let startTask = Task { try await engine.start() }
        await engine.setP2PTrafficAllowed(false)
        _ = try? await startTask.value
        let running = await engine.isRunning()
        XCTAssertFalse(running, "a start that raced with the block must not leave the engine running")
        await engine.stop()
    }

    func testRunningStateObserverReceivesStartAndStop() async throws {
        final class ObserverBox: @unchecked Sendable {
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
        }
        let directory = try TorrentTestSupport.makeTemporaryDirectory("TorrentEngineObserver")
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = TorrentEngine(
            config: TorrentEngineConfig(
                downloadDir: directory.path,
                bindPort: 0,
                listenPort: 0,
                disableDht: true,
                disableTrackers: true,
                ipv4Only: true
            )
        )
        let box = ObserverBox()
        await engine.observeRunningState { box.append($0) }
        _ = try await engine.start()
        await engine.setP2PTrafficAllowed(false)
        let values = box.snapshot()
        XCTAssertEqual(values, [false, true, false])
    }

}
