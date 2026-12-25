import Foundation
import Observation

// MARK: - Driver

@MainActor
protocol DownloadsDriving: AnyObject {
    var downloads: [DownloadItem] { get }
    var liveTransferStats: [String: DownloadLiveStats] { get }
    func pause(id: String) async throws
    func resume(id: String) async throws
    func delete(id: String) async throws
    func localPlaybackURL(titleID: String, episodeID: String?) -> URL?
}

extension DownloadManager: DownloadsDriving {}

// MARK: - One row

/// One moving "On the way" row. Only this object changes when its progress
/// or speed ticks, so only its row view re-renders.
@MainActor
@Observable
final class DownloadRowModel: Identifiable {
    let id: String

    private(set) var titleText: String = ""
    private(set) var detailText: String = ""
    private(set) var progress: Double = 0
    private(set) var state: DownloadState = .queued
    private(set) var imageURL: URL?
    private(set) var isBusy: Bool = false
    private(set) var isTorrent: Bool = false
    /// Increments every time `detailText` changes (for update measurement).
    private(set) var detailRevision: Int = 0

    @ObservationIgnored private var item: DownloadItem

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        item: DownloadItem,
        stats: DownloadLiveStats?,
        metadata: DownloadMetadata?,
        activeDownloadName: String?,
        isBusy: Bool
    ) {
        self.id = item.id
        self.item = item
        self.titleText = item.displayName
        self.detailText = DownloadDetail.text(
            for: item,
            stats: stats,
            activeDownloadName: activeDownloadName
        )
        self.progress = item.progressFraction
        self.state = item.state
        self.imageURL = metadata?.imageURL
        self.isBusy = isBusy
        self.isTorrent = DownloadDetail.isTorrent(item)
    }

    var isPausedOrFailed: Bool {
        state == .paused || state == .failed
    }

    var controlLabel: String {
        switch state {
        case .paused: return "Resume"
        case .failed: return "Try again"
        default: return "Pause"
        }
    }

    func apply(
        item: DownloadItem,
        stats: DownloadLiveStats?,
        metadata: DownloadMetadata?,
        activeDownloadName: String?,
        isBusy: Bool
    ) {
        let newTitle = item.displayName
        let newDetail = DownloadDetail.text(
            for: item,
            stats: stats,
            activeDownloadName: activeDownloadName
        )
        let newProgress = item.progressFraction
        let newState = item.state
        let newImage = metadata?.imageURL
        let newTorrent = DownloadDetail.isTorrent(item)

        self.item = item
        if titleText != newTitle { titleText = newTitle }
        if detailText != newDetail {
            detailText = newDetail
            detailRevision += 1
        }
        if abs(progress - newProgress) > 0.0001 { progress = newProgress }
        if state != newState { state = newState }
        if imageURL != newImage { imageURL = newImage }
        if isTorrent != newTorrent { isTorrent = newTorrent }
        if self.isBusy != isBusy { self.isBusy = isBusy }
    }

    func setBusy(_ busy: Bool) {
        if isBusy != busy { isBusy = busy }
    }
}

// MARK: - Screen model

/// Observes `DownloadManager` and publishes only what changed:
/// - ticking progress/speed updates just the one row model;
/// - the membership lists, finished groups, three-ready picks and storage
///   numbers are republished only when they really changed.
@MainActor
@Observable
final class DownloadsModel {
    private(set) var onTheWay: [DownloadRowModel] = []
    private(set) var finishedGroups: [FinishedDownloadGroup] = []
    private(set) var readyPicks: [DownloadReadyPick] = []
    private(set) var space: DownloadSpaceSnapshot = .zero
    private(set) var actionError: String?
    private(set) var hasLoaded = false

    // Update counters used by tests to measure what re-rendered.
    private(set) var structurePublishes = 0
    private(set) var spacePublishes = 0
    private(set) var finishedPublishes = 0
    private(set) var readyPublishes = 0

    @ObservationIgnored private var driver: DownloadsDriving!
    @ObservationIgnored private var resolveMetadata: (@MainActor @Sendable (DownloadItem) async -> DownloadMetadata)?
    @ObservationIgnored private var progressProvider: @MainActor @Sendable () -> [WatchProgress] = { [] }
    @ObservationIgnored private var cacheProvider: @MainActor @Sendable () -> (bytes: Int64, limit: Int64) = { (0, 0) }
    @ObservationIgnored private var freeBytesProvider: @MainActor @Sendable () -> Int64? = { nil }

    @ObservationIgnored private var rowsByID: [String: DownloadRowModel] = [:]
    @ObservationIgnored private var metadataByKey: [String: DownloadMetadata] = [:]
    @ObservationIgnored private var metadataTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var latestDownloads: [DownloadItem] = []
    @ObservationIgnored private var latestStats: [String: DownloadLiveStats] = [:]
    @ObservationIgnored private var latestProgress: [WatchProgress] = []
    @ObservationIgnored private var busyIDs: Set<String> = []
    @ObservationIgnored private var cacheBytes: Int64 = 0
    @ObservationIgnored private var cacheLimitBytes: Int64 = 0
    @ObservationIgnored private var freeBytes: Int64?
    @ObservationIgnored private var membershipSignature = ""
    @ObservationIgnored private var completedSignature = ""

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    /// Wires the model to the Download manager and the Profile/space
    /// providers after construction. Kept out of `init` so the Release
    /// optimizer never clones the @Observable initializer at the call site.
    func configure(
        driver: DownloadsDriving,
        resolveMetadata: @escaping @MainActor @Sendable (DownloadItem) async -> DownloadMetadata,
        progressProvider: @escaping @MainActor @Sendable () -> [WatchProgress],
        cacheProvider: @escaping @MainActor @Sendable () -> (bytes: Int64, limit: Int64),
        freeBytesProvider: @escaping @MainActor @Sendable () -> Int64?
    ) {
        self.driver = driver
        self.resolveMetadata = resolveMetadata
        self.progressProvider = progressProvider
        self.cacheProvider = cacheProvider
        self.freeBytesProvider = freeBytesProvider
        self.latestProgress = progressProvider()
    }

    // MARK: - Observation loop

    /// Runs until cancelled. Re-registers after every change.
    func run() async {
        guard let driver else { return }
        latestProgress = progressProvider()
        refreshSpace()
        consume(downloads: driver.downloads, stats: driver.liveTransferStats)

        while !Task.isCancelled {
            let holder = ContinuationHolder()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let once = OnceContinuation(continuation)
                    holder.value = once
                    if Task.isCancelled {
                        once.resume()
                        return
                    }
                    withObservationTracking {
                        _ = self.driver.downloads
                        _ = self.driver.liveTransferStats
                    } onChange: {
                        once.resume()
                    }
                }
            } onCancel: {
                holder.value?.resume()
            }
            guard !Task.isCancelled else { break }
            await Task.yield()
            guard !Task.isCancelled else { break }
            consume(downloads: driver.downloads, stats: driver.liveTransferStats)
        }
    }

    // MARK: - Inputs from the view

    func setProgress(_ progress: [WatchProgress]) {
        latestProgress = progress
        rebuildReadyPicks()
    }

    /// Re-reads cache usage, cache limit and free disk space.
    func refreshSpace() {
        let cache = cacheProvider()
        cacheBytes = max(0, cache.bytes)
        cacheLimitBytes = max(0, cache.limit)
        freeBytes = freeBytesProvider()
        publishSpace(force: false)
    }

    func clearActionError() {
        if actionError != nil { actionError = nil }
    }

    func reportError(_ message: String) {
        actionError = message
    }

    // MARK: - Consuming DownloadManager

    private func consume(downloads: [DownloadItem], stats: [String: DownloadLiveStats]) {
        if !hasLoaded { hasLoaded = true }
        latestDownloads = downloads
        latestStats = stats
        let activeName = DownloadDetail.activeDownloadName(in: downloads)
        let unfinished = downloads
            .filter { $0.state != .completed }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id < rhs.id
            }

        let signature = unfinished.map(\.id).joined(separator: "|")
        if signature != membershipSignature {
            membershipSignature = signature
            let ids = Set(unfinished.map(\.id))
            rowsByID = rowsByID.filter { ids.contains($0.key) }
            for item in unfinished where rowsByID[item.id] == nil {
                rowsByID[item.id] = DownloadRowModel(
                    item: item,
                    stats: stats[item.id],
                    metadata: metadata(for: item),
                    activeDownloadName: activeName,
                    isBusy: busyIDs.contains(item.id)
                )
            }
            onTheWay = unfinished.compactMap { rowsByID[$0.id] }
            structurePublishes += 1
        }

        for item in unfinished {
            rowsByID[item.id]?.apply(
                item: item,
                stats: stats[item.id],
                metadata: metadata(for: item),
                activeDownloadName: activeName,
                isBusy: busyIDs.contains(item.id)
            )
        }

        let completed = downloads.filter { $0.state == .completed }
        let completedSig = completed
            .map { "\($0.id)|\($0.titleID)|\($0.episodeID ?? "")|\($0.totalBytes)|\($0.displayName)" }
            .sorted()
            .joined(separator: "|")
        let completedChanged = completedSig != completedSignature
        if completedChanged {
            completedSignature = completedSig
            rebuildFinished()
            rebuildReadyPicks()
        }

        ensureMetadata(for: downloads)
        if completedChanged || signature != lastSpaceMembershipSignature {
            lastSpaceMembershipSignature = signature
            publishSpace(force: true)
        }
    }

    @ObservationIgnored private var lastSpaceMembershipSignature: String?

    private func publishSpace(force: Bool) {
        let snapshot = DownloadSpaceSnapshot.make(
            downloads: latestDownloads,
            cacheBytes: cacheBytes,
            cacheLimitBytes: cacheLimitBytes,
            freeBytes: freeBytes
        )
        if force || snapshot != space {
            guard snapshot != space else { return }
            space = snapshot
            spacePublishes += 1
        }
    }

    // MARK: - Derived lists

    private func metadataKey(_ item: DownloadItem) -> String {
        "\(item.titleID)|\(item.episodeID ?? "")"
    }

    private func metadata(for item: DownloadItem) -> DownloadMetadata? {
        metadataByKey[metadataKey(item)]
    }

    private func metadataByItemID() -> [String: DownloadMetadata] {
        var result: [String: DownloadMetadata] = [:]
        for item in latestDownloads {
            if let meta = metadata(for: item) { result[item.id] = meta }
        }
        return result
    }

    private func rebuildFinished() {
        let completed = latestDownloads.filter { $0.state == .completed }
        let groups = DownloadsGrouping.finishedGroups(
            downloads: completed,
            metadata: metadataByItemID()
        )
        if groups != finishedGroups {
            finishedGroups = groups
            finishedPublishes += 1
        }
    }

    private func rebuildReadyPicks() {
        let picks = DownloadsReadyPlanner.picks(
            downloads: latestDownloads,
            progress: latestProgress,
            metadata: metadataByItemID()
        )
        if picks != readyPicks {
            readyPicks = picks
            readyPublishes += 1
        }
    }

    private func ensureMetadata(for downloads: [DownloadItem]) {
        for item in downloads {
            let key = metadataKey(item)
            guard metadataByKey[key] == nil, metadataTasks[key] == nil else { continue }
            let itemForLookup = item
            let resolver = resolveMetadata
            metadataTasks[key] = Task { [weak self] in
                let meta: DownloadMetadata
                if let resolver {
                    meta = await resolver(itemForLookup)
                } else {
                    meta = .fallback(for: itemForLookup)
                }
                guard !Task.isCancelled, let self else { return }
                self.metadataTasks[key] = nil
                guard self.metadataByKey[key] == nil else { return }
                self.metadataByKey[key] = meta
                self.metadataArrived()
            }
        }
    }

    private func metadataArrived() {
        let activeName = DownloadDetail.activeDownloadName(in: latestDownloads)
        for row in onTheWay {
            guard let item = latestDownloads.first(where: { $0.id == row.id }) else { continue }
            row.apply(
                item: item,
                stats: latestStats[item.id],
                metadata: metadata(for: item),
                activeDownloadName: activeName,
                isBusy: busyIDs.contains(item.id)
            )
        }
        rebuildFinished()
        rebuildReadyPicks()
    }

    // MARK: - Actions

    func item(id: String) -> DownloadItem? {
        latestDownloads.first { $0.id == id }
    }

    func toggle(rowID: String) async {
        guard let row = rowsByID[rowID] else { return }
        switch row.state {
        case .paused, .failed:
            await resume(id: rowID)
        case .queued, .downloading:
            await pause(id: rowID)
        case .completed:
            break
        }
    }

    func pause(id: String) async {
        guard let driver else { return }
        await perform(id: id) {
            try await driver.pause(id: id)
        }
    }

    func resume(id: String) async {
        guard let driver else { return }
        await perform(id: id) {
            try await driver.resume(id: id)
        }
    }

    func delete(id: String) async {
        busyIDs.insert(id)
        rowsByID[id]?.setBusy(true)
        actionError = nil
        do {
            try await driver.delete(id: id)
        } catch {
            actionError = error.localizedDescription
        }
        busyIDs.remove(id)
        await Task.yield()
        consume(downloads: driver.downloads, stats: driver.liveTransferStats)
        refreshSpace()
    }

    private func perform(id: String, _ operation: () async throws -> Void) async {
        busyIDs.insert(id)
        rowsByID[id]?.setBusy(true)
        actionError = nil
        do {
            try await operation()
        } catch {
            actionError = error.localizedDescription
        }
        busyIDs.remove(id)
        rowsByID[id]?.setBusy(false)
        await Task.yield()
        consume(downloads: driver.downloads, stats: driver.liveTransferStats)
    }
}

// MARK: - Cancellation-safe continuation helpers

private final class OnceContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }
}

private final class ContinuationHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: OnceContinuation?

    var value: OnceContinuation? {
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
