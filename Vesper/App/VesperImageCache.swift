import Foundation
import UIKit

/// Two-tier artwork cache tuned for 120Hz ProMotion scrolling on iPad.
///
/// - **L1 memory (`NSCache`)**: decoded, display-ready `UIImage` instances capped at
///   300 items / ~120 MB and purged automatically by iPadOS under memory pressure.
/// - **L2 disk (`URLCache`)**: HTTP responses persisted to `Caches/Vesper/ImageCache`
///   (32 MB memory mirror, 250 MB on disk) through a dedicated `URLSession`.
/// - **In-flight deduplication**: concurrent callers for the same URL await one task.
/// - **Background decoding**: images are prepared with `byPreparingForDisplay()` off
///   the main thread before they ever reach SwiftUI.
/// - **Transient retry**: flaky-network failures retry once after a short backoff.
final class VesperImageCache: @unchecked Sendable {
    static let shared = VesperImageCache()

    // MARK: Tuning

    static let memoryCountLimit = 300
    static let memoryTotalCostLimit = 120 * 1024 * 1024
    static let diskMemoryCapacity = 32 * 1024 * 1024
    static let diskCapacity = 250 * 1024 * 1024
    static let requestTimeout: TimeInterval = 15
    static let maxConnectionsPerHost = 8
    static let retryDelay: TimeInterval = 0.3
    /// Seconds between further attempts for artwork that is on screen.
    static let laterAttempts: [TimeInterval] = [3, 10, 30, 60]

    // MARK: Storage

    /// L1 decoded-image cache (thread-safe).
    let memoryCache = NSCache<NSURL, UIImage>()
    /// L2 HTTP response cache backed by `Caches/Vesper/ImageCache`.
    let diskCache: URLCache
    private let session: URLSession

    private let lock = NSLock()
    private var inFlightLoads: [NSURL: InFlightLoad] = [:]

    private final class InFlightLoad {
        let task: Task<UIImage?, Never>

        init(_ task: Task<UIImage?, Never>) {
            self.task = task
        }
    }

    // MARK: Init

    /// Creates a cache. Production code uses `.shared`; tests can inject an isolated
    /// `URLSession` (e.g. `MockURLProtocol`) and `URLCache` backed by a temporary directory.
    init(session: URLSession? = nil, urlCache: URLCache? = nil) {
        let resolvedCache: URLCache
        if let urlCache {
            resolvedCache = urlCache
        } else if let session, let sessionCache = session.configuration.urlCache {
            resolvedCache = sessionCache
        } else {
            resolvedCache = Self.makeDefaultDiskCache()
        }
        diskCache = resolvedCache
        self.session = session ?? URLSession(configuration: Self.makeSessionConfiguration(urlCache: resolvedCache))

        memoryCache.name = "app.vesper.imagecache.memory"
        memoryCache.countLimit = Self.memoryCountLimit
        memoryCache.totalCostLimit = Self.memoryTotalCostLimit
    }

    // MARK: Public API

    /// Synchronous L1 lookup so SwiftUI can render cached artwork on the very first frame.
    func cachedImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url as NSURL)
    }

    /// Returns a display-ready image for `url`, consulting L1, then L2, then the network.
    /// Concurrent calls for the same URL share a single fetch task.
    func image(for url: URL) async -> UIImage? {
        let key = url as NSURL
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        let entry: InFlightLoad = lock.withLock {
            if let existing = inFlightLoads[key] {
                return existing
            }
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
                guard let self else { return nil }
                return await self.loadImage(for: url)
            }
            let newEntry = InFlightLoad(task)
            inFlightLoads[key] = newEntry
            return newEntry
        }

        let image = await entry.task.value

        lock.withLock {
            if inFlightLoads[key] === entry {
                inFlightLoads.removeValue(forKey: key)
            }
        }
        return image
    }

    /// Warms the cache for artwork that is about to scroll on screen.
    func prefetch(urls: [URL]) {
        for url in urls {
            let key = url as NSURL
            guard memoryCache.object(forKey: key) == nil else { continue }
            _ = Task.detached(priority: .utility) { [weak self] in
                _ = await self?.image(for: url)
            }
        }
    }

    /// Drops decoded images from L1 while keeping the L2 disk cache intact.
    func clearMemoryCache() {
        memoryCache.removeAllObjects()
    }

    /// Drops L1, L2, and any in-flight loads.
    func clearAll() {
        memoryCache.removeAllObjects()
        diskCache.removeAllCachedResponses()
        let entries: [InFlightLoad] = lock.withLock {
            let values = Array(inFlightLoads.values)
            inFlightLoads.removeAll()
            return values
        }
        for entry in entries {
            entry.task.cancel()
        }
    }

    // MARK: Configuration

    static func makeSessionConfiguration(urlCache: URLCache) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = urlCache
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.httpMaximumConnectionsPerHost = maxConnectionsPerHost
        return configuration
    }

    private static func makeDefaultDiskCache() -> URLCache {
        let fileManager = FileManager.default
        let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let directory = cachesDirectory
            .appendingPathComponent("Vesper", isDirectory: true)
            .appendingPathComponent("ImageCache", isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return URLCache(memoryCapacity: diskMemoryCapacity, diskCapacity: diskCapacity, directory: directory)
    }

    // MARK: Loading

    private func loadImage(for url: URL) async -> UIImage? {
        let key = url as NSURL
        let request = URLRequest(
            url: url,
            cachePolicy: .returnCacheDataElseLoad,
            timeoutInterval: Self.requestTimeout
        )

        // YouTube answers "not found" with a small grey picture, and the session
        // keeps that answer too. It must not pass for the still.
        if let cachedResponse = diskCache.cachedResponse(for: request) {
            if let http = cachedResponse.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                diskCache.removeCachedResponse(for: request)
                return await smallerStill(for: url)
            }
            if let image = await Self.decodeImage(from: cachedResponse.data, url: url) {
                guard !Task.isCancelled else { return nil }
                storeInMemory(image, for: key)
                return image
            }
        }

        var outcome = await fetch(request)
        if case .transientFailure = outcome {
            try? await Task.sleep(nanoseconds: UInt64(Self.retryDelay * 1_000_000_000))
            guard !Task.isCancelled else { return nil }
            outcome = await fetch(request)
        }

        if case .success(let image) = outcome {
            return image
        }
        if case .failure = outcome { return await smallerStill(for: url) }
        return nil
    }

    /// Older videos have no large still.
    private func smallerStill(for url: URL) async -> UIImage? {
        guard let smaller = BlackBars.smallerStill(for: url),
              let image = await loadImage(for: smaller) else { return nil }
        storeInMemory(image, for: url as NSURL)
        return image
    }

    private enum FetchOutcome {
        case success(UIImage)
        case transientFailure
        case failure
    }

    private func fetch(_ request: URLRequest) async -> FetchOutcome {
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return Self.isTransient(statusCode: http.statusCode) ? .transientFailure : .failure
            }
            guard let url = request.url, !data.isEmpty else {
                return .failure
            }
            guard let image = await Self.decodeImage(from: data, url: url) else {
                return .failure
            }
            guard !Task.isCancelled else { return .failure }

            storeInMemory(image, for: url as NSURL)
            // Persist explicitly so responses served through custom protocols or with
            // `.notAllowed` storage policies still land in the L2 disk cache.
            let cached = CachedURLResponse(response: response, data: data)
            diskCache.storeCachedResponse(cached, for: request)
            return .success(image)
        } catch is CancellationError {
            return .failure
        } catch let error as URLError {
            if error.code == .cancelled { return .failure }
            return Self.isTransient(error.code) ? .transientFailure : .failure
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain,
               Self.isTransient(URLError.Code(rawValue: nsError.code)) {
                return .transientFailure
            }
            return .failure
        }
    }

    // MARK: Decoding & cost

    private func storeInMemory(_ image: UIImage, for key: NSURL) {
        memoryCache.setObject(image, forKey: key, cost: Self.cost(of: image))
    }

    private static func decodeImage(from data: Data, url: URL) async -> UIImage? {
        guard var image = UIImage(data: data) else { return nil }
        if BlackBars.applies(to: url) { image = BlackBars.trimmed(image) }
        // Forces off-main-thread bitmapping so SwiftUI never decodes during a scroll frame.
        // `byPreparingForDisplay()` finishes on a background queue; we only return once the
        // display-ready bitmap exists, so the main thread never pays decode cost.
        if let prepared = await image.byPreparingForDisplay() {
            return prepared
        }
        return image
    }

    private static func cost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let scale = max(1, image.scale)
        let width = Int(image.size.width * scale)
        let height = Int(image.size.height * scale)
        return max(1, width * height * 4)
    }

    // MARK: Error classification

    private static func isTransient(statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

    private static func isTransient(_ code: URLError.Code) -> Bool {
        switch code {
        case .timedOut,
             .networkConnectionLost,
             .notConnectedToInternet,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .internationalRoamingOff,
             .dataNotAllowed,
             .callIsActive,
             .badServerResponse,
             .resourceUnavailable:
            return true
        default:
            return false
        }
    }
}
