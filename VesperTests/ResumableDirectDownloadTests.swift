import XCTest
@testable import Vesper

/// A direct Download goes on from the last saved byte, whatever stopped it.
@MainActor
final class ResumableDirectDownloadTests: XCTestCase {
    private var directories: [URL] = []
    private var transports: [ResumableDirectDownloadTransport] = []
    private var servers: [StreamingTestServer] = []

    override func tearDown() async throws {
        transports.forEach { $0.invalidate() }
        servers.forEach { $0.stop() }
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        transports = []
        servers = []
        directories = []
        try await super.tearDown()
    }

    // MARK: - Continuing

    func testPauseAndResumeAsksOnlyForWhatIsMissing() async throws {
        let body = pattern(400_000)
        let server = try makeServer { _ in .init(body: body, chunkSize: 10_000, chunkDelay: 0.02) }
        let (_, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await reach(120_000, item, in: manager)

        try await manager.pause(id: item.id)
        let paused = try current(item, in: manager)
        XCTAssertEqual(paused.state, .paused)
        XCTAssertGreaterThanOrEqual(paused.downloadedBytes, 120_000)
        XCTAssertEqual(paused.totalBytes, 400_000)

        try await manager.resume(id: item.id)
        XCTAssertGreaterThanOrEqual(try current(item, in: manager).downloadedBytes, paused.downloadedBytes)
        try await expectFinished(item, equals: body, in: manager)
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(firstByte(server.requests.last), paused.downloadedBytes - 65_536)
    }

    func testADroppedConnectionContinuesByItself() async throws {
        let body = pattern(400_000)
        let count = Counter()
        let server = try makeServer { _ in
            count.next() == 1
                ? .init(body: body, chunkSize: 10_000, chunkDelay: 0.005, dropAfter: 200_000)
                : .init(body: body, chunkSize: 10_000)
        }
        let (_, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await expectFinished(item, equals: body, in: manager)
        XCTAssertGreaterThan(firstByte(server.requests.last), 0)
    }

    func testAnExpiredLinkContinuesUnderTheNewOne() async throws {
        let body = pattern(400_000)
        let count = Counter()
        let server = try makeServer { request in
            if request.path == "/new.mkv" { return .init(body: body, chunkSize: 10_000) }
            return count.next() == 1
                ? .init(body: body, chunkSize: 10_000, chunkDelay: 0.005, dropAfter: 200_000)
                : .init(status: "403 Forbidden", body: Data("expired".utf8), supportRanges: false)
        }
        let (_, manager) = try await makeManager()
        manager.streamResolver = { item, _ in
            DirectDownloadSource(
                itemID: item.id,
                url: server.baseURL.appendingPathComponent("new.mkv"),
                headers: [:],
                displayName: item.displayName
            )
        }
        let item = try await enqueue(server.baseURL.appendingPathComponent("old.mkv"), in: manager)
        try await expectFinished(item, equals: body, in: manager)
        let fresh = server.requests.filter { $0.path == "/new.mkv" }
        XCTAssertEqual(fresh.count, 1)
        XCTAssertGreaterThan(firstByte(fresh.first), 0, "The new link must not start from zero")
    }

    func testANewLinkToAnotherFileStartsOver() async throws {
        for newSize in [400_000, 300_000, 90_000] {
            let old = pattern(400_000)
            let new = Data(pattern(newSize).map { $0 ^ 0x5a })
            let server = try makeServer { request in
                request.path == "/new.mkv"
                    ? .init(body: new, chunkSize: 10_000)
                    : .init(body: old, chunkSize: 10_000, chunkDelay: 0.02)
            }
            let (_, manager) = try await makeManager()
            let item = try await enqueue(server.baseURL.appendingPathComponent("old.mkv"), in: manager)
            try await reach(150_000, item, in: manager)
            try await manager.pause(id: item.id)
            manager.storeDirectSource(
                DirectDownloadSource(
                    itemID: item.id,
                    url: server.baseURL.appendingPathComponent("new.mkv"),
                    headers: [:],
                    displayName: item.displayName
                ),
                for: item.id
            )
            try await manager.resume(id: item.id)
            try await expectFinished(item, equals: new, in: manager)
        }
    }

    func testAnUnfinishedDownloadContinuesAfterVesperWasClosed() async throws {
        let body = pattern(400_000)
        let server = try makeServer { _ in .init(body: body, chunkSize: 10_000, chunkDelay: 0.01) }
        let downloads = try makeDirectory("relaunch-downloads")
        let profiles = try await TorrentTestSupport.makeProfileManager(baseDirectory: try makeDirectory("relaunch-store"))
        let (transport, first) = try await makeManager(downloads: downloads, profiles: profiles)
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: first)
        try await reach(150_000, item, in: first)
        transport.eventHandler = nil
        transport.invalidate()
        let requestsBefore = server.requests.count

        let (_, second) = try await makeManager(downloads: downloads, profiles: profiles)
        await second.restoreUnfinishedOnLaunch()
        try await expectFinished(item, equals: body, in: second)
        XCTAssertEqual(server.requests.count, requestsBefore + 1)
        XCTAssertGreaterThan(firstByte(server.requests.last), 0)
    }

    func testAServerThatCannotContinueStillFinishes() async throws {
        let body = pattern(200_000)
        let server = try makeServer { _ in
            .init(body: body, chunkSize: 10_000, chunkDelay: 0.01, supportRanges: false)
        }
        let (_, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await reach(50_000, item, in: manager)
        try await manager.pause(id: item.id)
        try await manager.resume(id: item.id)
        try await expectFinished(item, equals: body, in: manager)
    }

    func testAWebPageIsRefusedAndLeavesNothingBehind() async throws {
        let page = Data(("<!DOCTYPE html><html><body>" + String(repeating: "Blocked ", count: 500)).utf8)
        let server = try makeServer { _ in .init(headers: ["Content-Type": "video/mp4"], body: page) }
        let (_, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mp4"), in: manager)
        let failed = await wait { try? self.current(item, in: manager).state == .failed }
        XCTAssertTrue(failed)
        XCTAssertTrue(try XCTUnwrap(current(item, in: manager).errorMessage).contains("web page"))
        let left = try FileManager.default.contentsOfDirectory(atPath: manager.downloadDirectory(forID: item.id).path)
        XCTAssertEqual(left, [])
    }

    func testDeletingAnUnfinishedDownloadClearsItsBytes() async throws {
        let body = pattern(400_000)
        let server = try makeServer { _ in .init(body: body, chunkSize: 10_000, chunkDelay: 0.02) }
        let (_, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await reach(50_000, item, in: manager)
        let folder = manager.downloadDirectory(forID: item.id)
        try await manager.delete(id: item.id)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: - Leaving the app

    func testTheSystemTakesOverWhenVesperMayBeSuspended() async throws {
        let body = pattern(400_000)
        let server = try makeServer { _ in .init(body: body, chunkSize: 10_000, chunkDelay: 0.01) }
        let (transport, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await reach(100_000, item, in: manager)
        transport.setMayBeSuspended(true)
        try await expectFinished(item, equals: body, in: manager)
        let parts = server.requests.dropFirst()
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { firstByte($0) >= 100_000 && $0.range?.hasSuffix("-") == false })
    }

    func testComingBackTakesTheDownloadBack() async throws {
        let body = pattern(600_000)
        let server = try makeStaggeredServer(body)
        let (transport, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await reach(100_000, item, in: manager)
        transport.setMayBeSuspended(true)
        try await reach(150_000, item, in: manager)
        transport.setMayBeSuspended(false)
        try await expectFinished(item, equals: body, in: manager)
        XCTAssertEqual(server.requests.last?.range?.hasSuffix("-"), true, "The rest is downloaded live again")
    }

    func testPausingWhileTheSystemDownloadsKeepsFinishedParts() async throws {
        let body = pattern(600_000)
        let server = try makeStaggeredServer(body)
        let (transport, manager) = try await makeManager()
        let item = try await enqueue(server.baseURL.appendingPathComponent("movie.mkv"), in: manager)
        try await reach(100_000, item, in: manager)
        transport.setMayBeSuspended(true)
        try await reach(300_000, item, in: manager)
        try await manager.pause(id: item.id)
        XCTAssertGreaterThan(try current(item, in: manager).downloadedBytes, 100_000)
        transport.setMayBeSuspended(false)
        try await manager.resume(id: item.id)
        try await expectFinished(item, equals: body, in: manager)
    }

    func testPartsAreFewAndSpreadOverTime() {
        let mb: Int64 = 1_000_000
        let parts = ResumableDirectDownloadTransport.plan(
            [.init(from: 10 * mb, to: 40 * mb), .init(from: 100 * mb, to: 4_000 * mb)],
            minimumPartBytes: 32 * mb,
            bytesPerSecond: 4_000_000
        )
        XCTAssertLessThanOrEqual(parts.count, 102)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.span.to - $1.span.from }, 3_930 * mb)
        XCTAssertEqual(parts[0].delay, 0)
        XCTAssertEqual(parts[1].span.from, 100 * mb)
        XCTAssertEqual(parts[1].delay, 9.825, accuracy: 0.01, "One part's worth of time apart")
    }

    // MARK: - The partial file

    func testPartialFileKnowsItsGapsAndRejectsATruncatedFile() throws {
        let folder = try makeDirectory("partial")
        let partial = try PartialDownload.create(in: folder, totalBytes: 100, contentType: nil, contentDisposition: nil)
        XCTAssertNil(PartialDownload.progress(in: folder))
        try partial.write(Data(repeating: 1, count: 10), at: 0)
        try partial.write(Data(repeating: 2, count: 10), at: 40)
        try partial.write(Data(repeating: 1, count: 5), at: 10)
        XCTAssertEqual(partial.gaps, [.init(from: 15, to: 40), .init(from: 50, to: 100)])
        partial.close()
        XCTAssertEqual(PartialDownload.progress(in: folder), .init(savedBytes: 25, totalBytes: 100))

        let handle = try FileHandle(forWritingTo: partial.fileURL)
        try handle.truncate(atOffset: 20)
        try handle.close()
        XCTAssertNil(PartialDownload.load(in: folder))
    }

    // MARK: - Helpers

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = try TorrentTestSupport.makeTemporaryDirectory(label)
        directories.append(directory)
        return directory
    }

    private func makeServer(
        handler: @escaping @Sendable (StreamingTestServer.Request) -> StreamingTestServer.Route?
    ) throws -> StreamingTestServer {
        let server = try StreamingTestServer(handler: handler)
        servers.append(server)
        return server
    }

    /// Answers later parts more slowly: test sessions ignore the start times a
    /// background session keeps to.
    private func makeStaggeredServer(_ body: Data) throws -> StreamingTestServer {
        try makeServer { request in
            let isPart = request.range?.hasSuffix("-") == false
            let from = request.range?.dropFirst(6).split(separator: "-").first.flatMap { Double($0) } ?? 0
            var route = StreamingTestServer.Route(body: body, chunkSize: 10_000, chunkDelay: 0.02)
            if isPart { route.startDelay = from / 400_000 }
            return route
        }
    }

    private func makeManager(
        downloads: URL? = nil,
        profiles: ProfileManager? = nil
    ) async throws -> (ResumableDirectDownloadTransport, DownloadManager) {
        func configuration() -> URLSessionConfiguration {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpMaximumConnectionsPerHost = 2
            return configuration
        }
        let transport = ResumableDirectDownloadTransport(
            whole: BackgroundDirectDownloadTransport(configuration: configuration()),
            liveConfiguration: configuration(),
            partsConfiguration: configuration(),
            minimumPartBytes: 60_000
        )
        transports.append(transport)
        let store: ProfileManager
        if let profiles {
            store = profiles
        } else {
            store = try await TorrentTestSupport.makeProfileManager(baseDirectory: try makeDirectory("store"))
        }
        let manager = DownloadManager(
            profileManager: store,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver()),
            directTransport: transport,
            downloadsDirectory: try downloads ?? makeDirectory("downloads"),
            pollInterval: 1,
            directProgressInterval: 0.02,
            directPersistInterval: 0.1,
            directRetryBaseDelay: 0.05,
            directRestoreDrainDelay: 0.05
        )
        return (transport, manager)
    }

    private func enqueue(_ url: URL, in manager: DownloadManager) async throws -> DownloadItem {
        try await manager.enqueueDirectDownload(url: url, titleID: "tmdb:900", displayName: "Movie")
    }

    private func current(_ item: DownloadItem, in manager: DownloadManager) throws -> DownloadItem {
        try XCTUnwrap(manager.downloads.first { $0.id == item.id })
    }

    private func reach(_ bytes: Int64, _ item: DownloadItem, in manager: DownloadManager) async throws {
        let reached = await wait { try? self.current(item, in: manager).downloadedBytes >= bytes }
        XCTAssertTrue(reached, "Expected at least \(bytes) bytes")
        XCTAssertEqual(try current(item, in: manager).state, .downloading, "Finished too early for this test")
    }

    private func expectFinished(
        _ item: DownloadItem,
        equals body: Data,
        in manager: DownloadManager
    ) async throws {
        let finished = await wait { try? self.current(item, in: manager).state == .completed }
        let final = try current(item, in: manager)
        XCTAssertTrue(finished, "State: \(final.state), \(final.downloadedBytes) bytes, \(final.errorMessage ?? "no error")")
        guard finished else { return }
        XCTAssertTrue(try Data(contentsOf: URL(fileURLWithPath: final.outputPath)) == body, "The file must be whole")
        let files = try FileManager.default.contentsOfDirectory(atPath: manager.downloadDirectory(forID: item.id).path)
        XCTAssertEqual(files.count, 1, "Only the video may stay: \(files)")
    }

    private func wait(_ condition: () -> Bool?) async -> Bool {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if condition() == true { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition() == true
    }

    private func firstByte(_ request: StreamingTestServer.Request?) -> Int64 {
        guard let range = request?.range?.dropFirst("bytes=".count) else { return -1 }
        return range.split(separator: "-").first.flatMap { Int64($0) } ?? -1
    }

    private func pattern(_ count: Int) -> Data {
        // Never repeats within a 64 KB window, so a wrong offset can't pass.
        var state: UInt32 = 7
        return Data((0..<count).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        })
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
