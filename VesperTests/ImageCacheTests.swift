import SwiftUI
import XCTest
import UIKit
@testable import Vesper

final class ImageCacheTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        MockURLProtocol.reset()
        tempDirectory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("VesperImageCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        MockURLProtocol.reset()
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        @discardableResult
        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private func makeURLCache() -> URLCache {
        URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 250 * 1024 * 1024,
            directory: tempDirectory
        )
    }

    private func makeSession(urlCache: URLCache) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.urlCache = urlCache
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        configuration.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: configuration)
    }

    private func makeCache() -> (cache: VesperImageCache, urlCache: URLCache, session: URLSession) {
        let urlCache = makeURLCache()
        let session = makeSession(urlCache: urlCache)
        let cache = VesperImageCache(session: session, urlCache: urlCache)
        return (cache, urlCache, session)
    }

    private func makePNGData() -> Data {
        let width = 8
        let height = 8
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.91, green: 0.71, blue: 0.42, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = context.makeImage()!
        return UIImage(cgImage: cgImage).pngData()!
    }

    private func imageStub(for png: Data, delay: TimeInterval = 0) -> MockURLProtocol.Stub {
        MockURLProtocol.Stub(
            statusCode: 200,
            headers: ["Content-Type": "image/png"],
            body: png,
            delay: delay
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    // MARK: - Tests

    func testCacheConfigurationMatchesProMotionTuning() {
        let urlCache = makeURLCache()
        let configuration = VesperImageCache.makeSessionConfiguration(urlCache: urlCache)
        XCTAssertEqual(configuration.requestCachePolicy, .returnCacheDataElseLoad)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 15)
        XCTAssertEqual(configuration.httpMaximumConnectionsPerHost, 8)
        XCTAssertTrue(configuration.urlCache === urlCache)
        XCTAssertEqual(VesperImageCache.memoryCountLimit, 300)
        XCTAssertEqual(VesperImageCache.memoryTotalCostLimit, 120 * 1024 * 1024)

        let cache = VesperImageCache(session: makeSession(urlCache: urlCache), urlCache: urlCache)
        XCTAssertEqual(cache.memoryCache.countLimit, 300)
        XCTAssertEqual(cache.memoryCache.totalCostLimit, 120 * 1024 * 1024)
        XCTAssertEqual(cache.diskCache.memoryCapacity, 32 * 1024 * 1024)
        XCTAssertEqual(cache.diskCache.diskCapacity, 250 * 1024 * 1024)
    }

    func testL1MemoryCacheHitReturnsSynchronouslyWithZeroSecondNetworkRequest() async throws {
        let png = makePNGData()
        MockURLProtocol.setHandler { [png] _ in self.imageStub(for: png) }

        let (cache, _, _) = makeCache()
        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/l1-hit.png"))

        XCTAssertNil(cache.cachedImage(for: url))

        let first = await cache.image(for: url)
        let loaded = try XCTUnwrap(first)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        // Synchronous L1 lookup returns the exact decoded image with no network traffic.
        let synchronousHit = try XCTUnwrap(cache.cachedImage(for: url))
        XCTAssertTrue(synchronousHit === loaded)

        let second = await cache.image(for: url)
        XCTAssertNotNil(second)
        XCTAssertTrue(second === loaded)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)
    }

    func testInFlightDeduplicationSharesSingleRequestAcrossFourConcurrentCallers() async throws {
        let png = makePNGData()
        let counter = LockedCounter()
        MockURLProtocol.setHandler { [png] _ in
            counter.increment()
            return self.imageStub(for: png, delay: 0.25)
        }

        let (cache, _, _) = makeCache()
        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/dedup.png"))

        let images = await withTaskGroup(of: UIImage?.self, returning: [UIImage?].self) { group in
            for _ in 0..<4 {
                group.addTask { await cache.image(for: url) }
            }
            var results: [UIImage?] = []
            for await image in group {
                results.append(image)
            }
            return results
        }

        XCTAssertEqual(images.count, 4)
        XCTAssertTrue(images.allSatisfy { $0 != nil })
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)
        XCTAssertNotNil(cache.cachedImage(for: url))
    }

    func testL2DiskCacheServesImageToFreshCacheInstanceWithoutNetworkRequest() async throws {
        let png = makePNGData()
        MockURLProtocol.setHandler { [png] _ in self.imageStub(for: png) }

        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/l2-disk.png"))

        // One dedicated L2 disk cache (temp directory) shared across cache instances,
        // mirroring how URLCache persists responses across sessions.
        let urlCache = makeURLCache()
        let firstSession = makeSession(urlCache: urlCache)
        let firstCache = VesperImageCache(session: firstSession, urlCache: urlCache)

        let firstImage = await firstCache.image(for: url)
        XCTAssertNotNil(firstImage)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        // Dropping L1 forces the reload to come from the L2 disk cache.
        firstCache.clearMemoryCache()
        XCTAssertNil(firstCache.cachedImage(for: url))
        let fromDisk = await firstCache.image(for: url)
        XCTAssertNotNil(fromDisk)
        XCTAssertEqual(MockURLProtocol.requestCount, 1, "L2 hit must not trigger another HTTP request")

        // A fresh VesperImageCache instance has an empty L1, a new URLSession, and
        // the same on-disk URLCache: it must hydrate with zero network traffic.
        let freshSession = makeSession(urlCache: urlCache)
        let freshCache = VesperImageCache(session: freshSession, urlCache: urlCache)
        XCTAssertNil(freshCache.cachedImage(for: url), "Fresh instance must start with an empty L1")

        let freshImage = await freshCache.image(for: url)
        XCTAssertNotNil(freshImage)
        XCTAssertEqual(MockURLProtocol.requestCount, 1, "Fresh cache instance must hydrate from L2 without networking")
        XCTAssertNotNil(freshCache.cachedImage(for: url))
    }

    func testTransientFailureRetriesOnceAndSucceedsOnSecondAttempt() async throws {
        let png = makePNGData()
        let counter = LockedCounter()
        MockURLProtocol.setHandler { [png] _ in
            let attempt = counter.increment()
            if attempt == 1 {
                return MockURLProtocol.Stub(error: URLError(.timedOut))
            }
            return self.imageStub(for: png)
        }

        let (cache, _, _) = makeCache()
        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/retry.png"))

        let startedAt = Date()
        let image = await cache.image(for: url)
        let elapsed = Date().timeIntervalSince(startedAt)

        XCTAssertNotNil(image)
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)
        XCTAssertGreaterThanOrEqual(elapsed, 0.25, "Retry must wait for the 300ms backoff")
        XCTAssertNotNil(cache.cachedImage(for: url))
    }

    func testPersistentTransientFailureReturnsNilAfterOneRetryAndDoesNotPoisonLaterRequests() async throws {
        let png = makePNGData()
        let counter = LockedCounter()
        MockURLProtocol.setHandler { [png] _ in
            let attempt = counter.increment()
            if attempt <= 2 {
                return MockURLProtocol.Stub(error: URLError(.networkConnectionLost))
            }
            return self.imageStub(for: png)
        }

        let (cache, _, _) = makeCache()
        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/flaky.png"))

        let failed = await cache.image(for: url)
        XCTAssertNil(failed)
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)
        XCTAssertNil(cache.cachedImage(for: url))

        // The failed in-flight entry must be cleaned up so a later attempt can recover.
        let recovered = await cache.image(for: url)
        XCTAssertNotNil(recovered)
        XCTAssertEqual(counter.value, 3)
        XCTAssertEqual(MockURLProtocol.requestCount, 3)
        XCTAssertNotNil(cache.cachedImage(for: url))
    }

    func testNonTransientHTTPFailureDoesNotRetry() async throws {
        let counter = LockedCounter()
        MockURLProtocol.setHandler { _ in
            counter.increment()
            return MockURLProtocol.Stub(statusCode: 404, headers: [:], body: Data())
        }

        let (cache, _, _) = makeCache()
        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/missing.png"))

        let image = await cache.image(for: url)
        XCTAssertNil(image)
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)
    }

    /// YouTube sends a grey picture along with "not found", and it was shown
    /// from the disk cache the second time.
    func testTheNotFoundPictureIsNeverShown() async throws {
        let (cache, disk, _) = makeCache()
        let large = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/abc/hq720.jpg"))
        func picture(_ width: CGFloat) -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: width * 9 / 16), format: format)
                .jpegData(withCompressionQuality: 0.8) { context in
                    UIColor.orange.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: width, height: width))
                }
        }
        let grey = picture(112), small = picture(320)
        MockURLProtocol.setHandler { request in
            let isSmall = request.url.lastPathComponent == "mqdefault.jpg"
            return MockURLProtocol.Stub(statusCode: isSmall ? 200 : 404, headers: [:], body: isSmall ? small : grey)
        }
        let answer = try XCTUnwrap(HTTPURLResponse(url: large, statusCode: 404, httpVersion: nil, headerFields: nil))
        disk.storeCachedResponse(CachedURLResponse(response: answer, data: grey), for: URLRequest(url: large))

        let image = await cache.image(for: large)
        XCTAssertEqual(image?.size.width, 320)
    }

    func testPrefetchWarmsL1CacheForUpcomingArtwork() async throws {
        let png = makePNGData()
        MockURLProtocol.setHandler { [png] _ in self.imageStub(for: png) }

        let (cache, _, _) = makeCache()
        let first = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w342/prefetch-1.png"))
        let second = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w342/prefetch-2.png"))

        cache.prefetch(urls: [first, second, first])

        let warmed = await waitUntil {
            cache.cachedImage(for: first) != nil && cache.cachedImage(for: second) != nil
        }
        XCTAssertTrue(warmed)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)

        let image = await cache.image(for: first)
        XCTAssertNotNil(image)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)
    }

    func testClearMemoryCacheKeepsDiskLayerWhileClearAllEvictsBothTiers() async throws {
        let png = makePNGData()
        MockURLProtocol.setHandler { [png] _ in self.imageStub(for: png) }

        let (cache, _, _) = makeCache()
        let url = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/clear-all.png"))

        let first = await cache.image(for: url)
        XCTAssertNotNil(first)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        cache.clearMemoryCache()
        XCTAssertNil(cache.cachedImage(for: url))
        let fromDisk = await cache.image(for: url)
        XCTAssertNotNil(fromDisk)
        XCTAssertEqual(MockURLProtocol.requestCount, 1)

        cache.clearAll()
        XCTAssertNil(cache.cachedImage(for: url))
        // URLCache purges its disk store asynchronously; give it a beat before refetching.
        try await Task.sleep(nanoseconds: 700_000_000)
        let refetched = await cache.image(for: url)
        XCTAssertNotNil(refetched)
        XCTAssertEqual(MockURLProtocol.requestCount, 2)
    }

    // MARK: - Crop

    /// A title without a wide still shows its poster in a wide card. The faces
    /// sit in the upper part and must stay in the picture.
    @MainActor
    func testPosterInWideCardKeepsTheUpperPart() throws {
        let faces = 0.2 ..< 0.4
        for size in [CGSize(width: 560, height: 264), CGSize(width: 320, height: 180)] {
            let shown = try redRows(ofPicture: CGSize(width: 200, height: 300), red: faces, in: size)
            let expected = size.width * 1.5 * 0.2
            XCTAssertEqual(CGFloat(shown), expected, accuracy: 4, "faces are cut in \(size)")
        }
    }

    @MainActor
    func testWidePictureIsStillCutFromTheMiddle() throws {
        let shown = try redRows(
            ofPicture: CGSize(width: 320, height: 180),
            red: 0.4 ..< 0.6,
            in: CGSize(width: 320, height: 90)
        )
        XCTAssertEqual(CGFloat(shown), 36, accuracy: 3)
    }

    /// Cards never cut a picture of the other shape: all of it is there.
    @MainActor
    func testCardsShowAPictureOfTheOtherShapeWhole() throws {
        let poster = CGSize(width: 200, height: 300), still = CGSize(width: 320, height: 180)
        let inWide = try redRows(
            ofPicture: poster, red: 0 ..< 0.1, in: CGSize(width: 320, height: 180), shape: .whole(.center)
        )
        XCTAssertEqual(CGFloat(inWide), 18, accuracy: 2)
        let inTall = try redRows(
            ofPicture: still, red: 0.4 ..< 0.6, in: CGSize(width: 200, height: 300), shape: .whole(.center)
        )
        XCTAssertEqual(CGFloat(inTall), 200 / 16 * 9 * 0.2, accuracy: 3)
    }

    func testOnlyAPictureOfTheOtherShapeNeedsAFill() {
        let wide = CGSize(width: 320, height: 180), tall = CGSize(width: 200, height: 300)
        XCTAssertTrue(SoftFill.isNeeded(picture: tall, frame: wide))
        XCTAssertTrue(SoftFill.isNeeded(picture: wide, frame: tall))
        XCTAssertFalse(SoftFill.isNeeded(picture: wide, frame: wide))
        XCTAssertFalse(SoftFill.isNeeded(picture: CGSize(width: 480, height: 360), frame: wide))
        XCTAssertFalse(SoftFill.isNeeded(picture: tall, frame: CGSize(width: 80, height: 80)))
        XCTAssertFalse(SoftFill.isNeeded(picture: .zero, frame: wide))
    }

    /// Draws a blue picture with a red band and counts the red rows on screen.
    @MainActor
    private func redRows(ofPicture size: CGSize, red: Range<Double>, in frame: CGSize, shape: ArtworkShape = .crop) throws -> Int {
        let picture = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.red.setFill()
            context.fill(CGRect(
                x: 0,
                y: size.height * red.lowerBound,
                width: size.width,
                height: size.height * (red.upperBound - red.lowerBound)
            ))
        }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/\(UUID().uuidString).jpg"))
        VesperImageCache.shared.memoryCache.setObject(picture, forKey: url as NSURL)
        defer { VesperImageCache.shared.memoryCache.removeObject(forKey: url as NSURL) }

        let renderer = ImageRenderer(
            content: VesperCachedImage(url: url, shape: shape) { Color.green }
                .frame(width: frame.width, height: frame.height)
        )
        renderer.scale = 1
        let shown = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(shown.height, Int(frame.height))

        var pixels = [UInt8](repeating: 0, count: shown.width * shown.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: shown.width,
            height: shown.height,
            bitsPerComponent: 8,
            bytesPerRow: shown.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(shown, in: CGRect(x: 0, y: 0, width: shown.width, height: shown.height))
        return (0 ..< shown.height).filter { row in
            let pixel = (row * shown.width + shown.width / 2) * 4
            return pixels[pixel] > 150 && pixels[pixel + 2] < 100
        }.count
    }
}
