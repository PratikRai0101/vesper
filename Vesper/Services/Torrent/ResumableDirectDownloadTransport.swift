import Foundation

/// Downloads a direct link into a partial file on disk, so a Download that
/// stops for any reason goes on from the last saved byte.
///
/// - While Vesper runs, an ordinary connection writes straight into the file at
///   full speed ("live").
/// - When iPadOS may suspend Vesper, the missing stretches are handed to a
///   background `URLSession` as parts, which carry on without the app.
/// - A server that can't continue a file, and Downloads begun by earlier
///   versions, use `BackgroundDirectDownloadTransport` as one whole transfer.
///
/// All state is confined to `work`.
final class ResumableDirectDownloadTransport: NSObject, DirectDownloadTransport, @unchecked Sendable {
    static let partsSessionIdentifier = "app.vesper.ipad.direct-downloads-parts"
    static let shared = ResumableDirectDownloadTransport()

    /// Already saved bytes fetched again on every continue, to prove the link
    /// still points at the same file.
    static let overlapBytes: Int64 = 64 * 1024
    /// Task IDs of this transport never collide with URLSession's own.
    private static let firstTaskID = 1_000_000

    private final class Transfer {
        let itemID: String
        let taskID: Int
        var request: URLRequest
        /// The live connection, if there is one.
        var liveTask: URLSessionDataTask?
        var requestedFrom: Int64 = 0
        var writeOffset: Int64 = 0
        var overlapExpected = Data()
        var overlapReceived = Data()
        var acceptedResponse = false
        var checkedStart = false
        var savedInThisRequest = false
        /// Measures the live speed, to space out background parts.
        var speedStart: Date?
        var speedBytes: Int64 = 0
        /// Background parts by task identifier, with the bytes they have so far.
        var parts: [Int: Int64] = [:]
        var partFailed = false
        var lastProgress = Date.distantPast
        var lastSave = Date()

        init(itemID: String, taskID: Int, request: URLRequest) {
            self.itemID = itemID
            self.taskID = taskID
            self.request = request
        }
    }

    private struct PartLabel: Codable {
        var item: String
        var from: Int64
        var to: Int64
    }

    private let whole: BackgroundDirectDownloadTransport
    private let work = DispatchQueue(label: "app.vesper.resumable-download", qos: .utility)
    private let delegateQueue: OperationQueue
    private let liveConfiguration: URLSessionConfiguration
    private let partsConfiguration: URLSessionConfiguration
    private let minimumPartBytes: Int64
    private var liveSessionStorage: URLSession?
    private var partsSessionStorage: URLSession?
    private var didAdoptParts = false
    /// Parts that reported in before the list of running ones was read.
    private var partsEndedEarly: Set<Int> = []

    private var destinations: [String: DirectDownloadDestination] = [:]
    private var resolver: (@Sendable (String) -> DirectDownloadDestination?)?
    private var transfers: [String: Transfer] = [:]
    private var partials: [String: PartialDownload] = [:]
    private var nextTaskID = firstTaskID
    private var mayBeSuspended = false
    private var partsCompletionHandler: (() -> Void)?

    private let handlerLock = NSLock()
    private var handlerStorage: DirectDownloadEventHandler?
    /// Items handed to the whole-file transport while the manager already knows
    /// them under one of our task IDs.
    private var wholeTaskIDs: [String: Int] = [:]

    init(
        whole: BackgroundDirectDownloadTransport = .shared,
        liveConfiguration: URLSessionConfiguration? = nil,
        partsConfiguration: URLSessionConfiguration? = nil,
        minimumPartBytes: Int64 = 32 * 1024 * 1024
    ) {
        self.whole = whole
        self.liveConfiguration = liveConfiguration ?? Self.makeLiveConfiguration()
        self.partsConfiguration = partsConfiguration ?? {
            let configuration = BackgroundDirectDownloadTransport.makeBackgroundConfiguration(
                identifier: Self.partsSessionIdentifier
            )
            configuration.httpMaximumConnectionsPerHost = 2
            return configuration
        }()
        self.minimumPartBytes = max(1, minimumPartBytes)
        let queue = OperationQueue()
        queue.name = "app.vesper.resumable-download-delegate"
        queue.maxConcurrentOperationCount = 1
        queue.underlyingQueue = work
        self.delegateQueue = queue
        super.init()
    }

    private static func makeLiveConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        return configuration
    }

    // MARK: - DirectDownloadTransport

    var eventHandler: DirectDownloadEventHandler? {
        get { handlerLock.withLock { handlerStorage } }
        set {
            handlerLock.withLock { handlerStorage = newValue }
            guard let newValue else {
                whole.eventHandler = nil
                return
            }
            whole.eventHandler = { [weak self] event in
                await newValue(self?.renumbered(event) ?? event)
            }
        }
    }

    func registerDestination(_ destination: DirectDownloadDestination) {
        whole.registerDestination(destination)
        work.async { self.destinations[destination.itemID] = destination }
    }

    func unregisterDestination(itemID: String) {
        whole.unregisterDestination(itemID: itemID)
        work.async { self.destinations.removeValue(forKey: itemID) }
    }

    func setDestinationResolver(_ resolver: @escaping @Sendable (String) -> DirectDownloadDestination?) {
        whole.setDestinationResolver(resolver)
        work.async { self.resolver = resolver }
    }

    func start(itemID: String, request: URLRequest, resumeData: Data?) async throws -> Int {
        await adoptParts()
        let taskID: Int? = try await onWork {
            guard let destination = self.destinations[itemID] else {
                throw DirectDownloadTransportError.missingDestination
            }
            self.stop(itemID)
            let partial = self.partial(for: itemID)
            // Resume data from an earlier version only fits the transfer that made it.
            if partial == nil, let resumeData, !resumeData.isEmpty { return nil }
            let transfer = Transfer(itemID: itemID, taskID: self.makeTaskID(), request: request)
            self.transfers[itemID] = transfer
            self.setWholeTaskID(nil, for: itemID)
            try? FileManager.default.createDirectory(
                at: destination.directory,
                withIntermediateDirectories: true
            )
            self.carryOn(transfer)
            return transfer.taskID
        }
        if let taskID { return taskID }
        return try await whole.start(itemID: itemID, request: request, resumeData: resumeData)
    }

    func pause(itemID: String) async -> DirectDownloadPauseOutcome {
        await adoptParts()
        let wasOurs = await onWork { () -> Bool in
            let found = self.transfers[itemID] != nil
            self.stop(itemID)
            return found
        }
        var outcome = DirectDownloadPauseOutcome()
        if !wasOurs {
            setWholeTaskID(nil, for: itemID)
            outcome = await whole.pause(itemID: itemID)
            guard outcome.resumeData?.isEmpty != false else { return outcome }
        }
        let kept = await onWork { () -> PartialDownload.Progress? in
            guard let partial = self.partial(for: itemID) else { return nil }
            defer { self.release(itemID) }
            return .init(savedBytes: partial.savedBytes, totalBytes: partial.totalBytes)
        }
        guard let kept else { return outcome }
        return DirectDownloadPauseOutcome(
            downloadedBytes: kept.savedBytes,
            totalBytes: kept.totalBytes,
            isKeptOnDisk: true
        )
    }

    /// Stops the transfer. What is saved stays in the Download's folder until
    /// the manager deletes that folder.
    func cancel(itemID: String) async {
        await adoptParts()
        await onWork {
            self.stop(itemID)
            self.release(itemID)
            self.setWholeTaskID(nil, for: itemID)
        }
        await whole.cancel(itemID: itemID)
    }

    func activeTasks() async -> [DirectDownloadActiveTask] {
        await adoptParts()
        let ours = await onWork {
            self.transfers.values.map { transfer in
                let partial = self.partial(for: transfer.itemID)
                return DirectDownloadActiveTask(
                    itemID: transfer.itemID,
                    taskID: transfer.taskID,
                    downloadedBytes: self.downloadedBytes(of: transfer),
                    totalBytes: partial?.totalBytes
                )
            }
        }
        let known = Set(ours.map(\.itemID))
        let others = await whole.activeTasks().filter { !known.contains($0.itemID) }
        return ours + others.map { task in
            var task = task
            task.taskID = wholeTaskID(for: task.itemID) ?? task.taskID
            return task
        }
    }

    /// `true` hands every live transfer to the system; `false` takes them back.
    func setMayBeSuspended(_ value: Bool) {
        work.async {
            guard self.mayBeSuspended != value else { return }
            self.mayBeSuspended = value
            for transfer in Array(self.transfers.values) {
                if value {
                    guard transfer.liveTask != nil else { continue }
                    self.stopLive(transfer)
                    self.carryOn(transfer)
                } else if !transfer.parts.isEmpty {
                    self.takeBack(transfer)
                }
            }
        }
    }

    func invalidate() {
        work.sync {
            liveSessionStorage?.invalidateAndCancel()
            partsSessionStorage?.invalidateAndCancel()
            liveSessionStorage = nil
            partsSessionStorage = nil
            for itemID in Array(partials.keys) { release(itemID) }
            transfers.removeAll()
        }
        whole.invalidate()
    }

    /// iPadOS woke Vesper because background parts finished.
    func handleBackgroundEvents(completionHandler: @escaping () -> Void) {
        work.async {
            self.partsCompletionHandler = completionHandler
            self.mayBeSuspended = true
            _ = self.partsSession()
        }
        Task { await adoptParts() }
    }

    // MARK: - Choosing how to continue

    /// Continues from what is on disk: live, as background parts, or as a whole
    /// file when nothing is known about the file yet and the app may stop.
    private func carryOn(_ transfer: Transfer) {
        guard transfers[transfer.itemID] === transfer else { return }
        let partial = partial(for: transfer.itemID)
        if let partial, partial.isComplete {
            finish(transfer, partial: partial)
        } else if !mayBeSuspended {
            startLive(transfer, partial: partial)
        } else if let partial {
            startParts(transfer, partial: partial)
        } else {
            startWhole(transfer)
        }
    }

    private func startWhole(_ transfer: Transfer) {
        let itemID = transfer.itemID
        stop(itemID)
        if let partial = partial(for: itemID) {
            partial.discard()
            partials.removeValue(forKey: itemID)
            whole.emit(.restarted(itemID: itemID, taskID: transfer.taskID))
        }
        setWholeTaskID(transfer.taskID, for: itemID)
        let request = transfer.request
        let taskID = transfer.taskID
        Task {
            do {
                _ = try await whole.start(itemID: itemID, request: request, resumeData: nil)
                // A pause or delete can land while the switch is under way.
                if wholeTaskID(for: itemID) != taskID { await whole.cancel(itemID: itemID) }
            } catch {
                whole.emit(.failed(
                    itemID: itemID,
                    taskID: taskID,
                    reason: .network(error.localizedDescription),
                    wasResume: false,
                    resumeData: nil,
                    isTransient: false
                ))
            }
        }
    }

    private func finish(_ transfer: Transfer, partial: PartialDownload) {
        let itemID = transfer.itemID
        guard let destination = destination(for: itemID) else {
            fail(transfer, .network("The Download's destination is unavailable."), isTransient: false)
            return
        }
        try? partial.save()
        if let failure = DirectDownloadRules.validateFinishedFile(at: partial.fileURL) {
            discardPartial(itemID)
            fail(transfer, .wire(failure), isTransient: false)
            return
        }
        let url = transfer.request.url ?? destination.originalURL
        var headers: [String: String] = [:]
        headers["Content-Type"] = partial.contentType
        headers["Content-Disposition"] = partial.contentDisposition
        let name = DirectDownloadRules.resolvedFileName(
            response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers),
            url: url,
            displayName: destination.displayName,
            streamTitle: destination.streamTitle
        )
        let finalURL = destination.directory.appendingPathComponent(name, isDirectory: false)
        do {
            try partial.finish(as: finalURL)
        } catch {
            fail(transfer, Self.saveFailure, isTransient: false)
            return
        }
        partials.removeValue(forKey: itemID)
        transfers.removeValue(forKey: itemID)
        whole.emit(.finished(
            itemID: itemID,
            taskID: transfer.taskID,
            fileURL: finalURL,
            totalBytes: partial.totalBytes
        ))
    }

    /// Reports a failure. What is saved stays for the next try.
    private func fail(_ transfer: Transfer, _ reason: DirectDownloadFailureReason, isTransient: Bool) {
        guard transfers[transfer.itemID] === transfer else { return }
        stop(transfer.itemID)
        release(transfer.itemID)
        whole.emit(.failed(
            itemID: transfer.itemID,
            taskID: transfer.taskID,
            reason: reason,
            wasResume: false,
            resumeData: nil,
            isTransient: isTransient
        ))
    }

    /// The link now leads to another file: what is saved is of no use.
    private func startOver(_ transfer: Transfer) {
        stopLive(transfer)
        discardPartial(transfer.itemID)
        whole.emit(.restarted(itemID: transfer.itemID, taskID: transfer.taskID))
        carryOn(transfer)
    }

    private static let saveFailure = DirectDownloadFailureReason.network(
        "Could not save the downloaded file. Check free space and try again."
    )

    // MARK: - Live

    private func startLive(_ transfer: Transfer, partial: PartialDownload?) {
        let gap = partial?.firstGap ?? PartialDownload.ByteSpan(from: 0, to: .max)
        let overlap = min(Self.overlapBytes, partial?.savedRun(before: gap.from) ?? 0)
        transfer.overlapExpected = overlap > 0
            ? ((try? partial?.read(at: gap.from - overlap, count: Int(overlap))) ?? Data())
            : Data()
        transfer.overlapReceived = Data()
        transfer.requestedFrom = gap.from - Int64(transfer.overlapExpected.count)
        transfer.writeOffset = gap.from
        transfer.acceptedResponse = false
        transfer.checkedStart = gap.from >= 1024
        transfer.savedInThisRequest = false
        transfer.speedStart = nil
        transfer.speedBytes = 0

        var request = transfer.request
        // Only the last stretch may be open-ended.
        let end = partial.map { gap.to < $0.totalBytes ? String(gap.to - 1) : "" } ?? ""
        request.setValue("bytes=\(transfer.requestedFrom)-\(end)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.timeoutInterval = 30
        let task = liveSession().dataTask(with: request)
        task.taskDescription = transfer.itemID
        transfer.liveTask = task
        task.resume()
    }

    private func stopLive(_ transfer: Transfer) {
        transfer.liveTask?.cancel()
        transfer.liveTask = nil
        try? partials[transfer.itemID]?.save()
    }

    private func liveTransfer(for task: URLSessionTask) -> Transfer? {
        guard let itemID = task.taskDescription,
              let transfer = transfers[itemID],
              transfer.liveTask === task else { return nil }
        return transfer
    }

    /// Decides what the answer to a live request means. Returns whether its
    /// body should be read.
    private func accept(_ response: HTTPURLResponse, for transfer: Transfer) -> Bool {
        let itemID = transfer.itemID
        let status = response.statusCode
        let partial = partial(for: itemID)
        if status == 416 {
            // The file is shorter than what is saved, or empty.
            if partial == nil { startWhole(transfer) } else { startOver(transfer) }
            return false
        }
        if let failure = DirectDownloadRules.classifyResponse(
            statusCode: status,
            url: transfer.request.url ?? response.url ?? URL(fileURLWithPath: "/"),
            contentType: response.value(forHTTPHeaderField: "Content-Type")
        ) {
            fail(transfer, .wire(failure), isTransient: Self.isBusy(status))
            return false
        }
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        guard status == 206, encoding == "identity",
              let range = Self.contentRange(of: response),
              range.from == transfer.requestedFrom else {
            // This server can't continue a file.
            startWhole(transfer)
            return false
        }
        if let partial {
            guard partial.totalBytes == range.total else {
                startOver(transfer)
                return false
            }
        } else {
            guard let destination = destination(for: itemID),
                  let created = try? PartialDownload.create(
                      in: destination.directory,
                      totalBytes: range.total,
                      contentType: response.value(forHTTPHeaderField: "Content-Type"),
                      contentDisposition: response.value(forHTTPHeaderField: "Content-Disposition")
                  ) else {
                fail(transfer, Self.saveFailure, isTransient: false)
                return false
            }
            partials[itemID] = created
        }
        transfer.acceptedResponse = true
        return true
    }

    private func receive(_ received: Data, for transfer: Transfer) {
        guard transfer.acceptedResponse, let partial = partial(for: transfer.itemID) else { return }
        var data = received
        let missingOverlap = transfer.overlapExpected.count - transfer.overlapReceived.count
        if missingOverlap > 0 {
            transfer.overlapReceived.append(data.prefix(missingOverlap))
            data = Data(data.dropFirst(missingOverlap))
            guard transfer.overlapReceived.count == transfer.overlapExpected.count else { return }
            guard transfer.overlapReceived == transfer.overlapExpected else {
                startOver(transfer)
                return
            }
        }
        data = Data(data.prefix(Int(clamping: partial.totalBytes - transfer.writeOffset)))
        guard !data.isEmpty else { return }
        do {
            try partial.write(data, at: transfer.writeOffset)
            transfer.writeOffset += Int64(data.count)
            transfer.savedInThisRequest = true
            transfer.speedBytes += Int64(data.count)
            if transfer.speedStart == nil { transfer.speedStart = Date() }
            if !transfer.checkedStart, transfer.writeOffset >= min(1024, partial.totalBytes) {
                transfer.checkedStart = true
                if let failure = DirectDownloadRules.validateBody(try partial.read(at: 0, count: 1024)) {
                    discardPartial(transfer.itemID)
                    fail(transfer, .wire(failure), isTransient: false)
                    return
                }
            }
            if Date().timeIntervalSince(transfer.lastSave) >= 3 {
                transfer.lastSave = Date()
                try partial.save()
            }
        } catch {
            fail(transfer, Self.saveFailure, isTransient: false)
            return
        }
        reportProgress(transfer)
    }

    private func liveEnded(_ transfer: Transfer, error: Error?) {
        transfer.liveTask = nil
        try? partial(for: transfer.itemID)?.save()
        if let error {
            fail(
                transfer,
                .network(BackgroundDirectDownloadTransport.plainMessage(for: error)),
                isTransient: Self.isWorthRetrying(error)
            )
        } else if transfer.savedInThisRequest || partial(for: transfer.itemID)?.isComplete == true {
            // The stretch is done, or the server ended the answer early.
            carryOn(transfer)
        } else {
            fail(transfer, .network("The network connection was lost. Try again."), isTransient: true)
        }
    }

    // MARK: - Background parts

    struct PartPlan: Equatable {
        var span: PartialDownload.ByteSpan
        /// Seconds from now.
        var delay: TimeInterval
    }

    /// Cuts what is missing into about a hundred parts at most: small enough
    /// that a stopped one loses little, few enough for the system to take them
    /// all at once. They are spread over time as well, because a server may
    /// refuse someone who asks for everything together, and the system doesn't
    /// always keep to `httpMaximumConnectionsPerHost`.
    static func plan(
        _ gaps: [PartialDownload.ByteSpan],
        minimumPartBytes: Int64,
        bytesPerSecond: Double
    ) -> [PartPlan] {
        let missing = gaps.reduce(0) { $0 + $1.to - $1.from }
        let size = max(minimumPartBytes, missing / 100 + 1)
        let spacing = Double(size) / max(bytesPerSecond, 250_000)
        var parts: [PartPlan] = []
        for gap in gaps {
            var from = gap.from
            while from < gap.to {
                let to = min(gap.to, from + size)
                parts.append(PartPlan(span: .init(from: from, to: to), delay: Double(parts.count) * spacing))
                from = to
            }
        }
        return parts
    }

    private func startParts(_ transfer: Transfer, partial: PartialDownload) {
        let elapsed = transfer.speedStart.map { Date().timeIntervalSince($0) } ?? 0
        let parts = Self.plan(
            partial.gaps,
            minimumPartBytes: minimumPartBytes,
            bytesPerSecond: elapsed > 0.1 ? Double(transfer.speedBytes) / elapsed : 3_000_000
        )
        let session = partsSession()
        transfer.partFailed = false
        for part in parts {
            var request = transfer.request
            request.setValue("bytes=\(part.span.from)-\(part.span.to - 1)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let task = session.downloadTask(with: request)
            let label = PartLabel(item: transfer.itemID, from: part.span.from, to: part.span.to)
            task.taskDescription = (try? JSONEncoder().encode(label)).map { String(decoding: $0, as: UTF8.self) }
            if part.delay > 0 { task.earliestBeginDate = Date(timeIntervalSinceNow: part.delay) }
            transfer.parts[task.taskIdentifier] = 0
            task.resume()
        }
    }

    /// Back in the app: parts that already hold bytes finish, the rest is
    /// downloaded live.
    private func takeBack(_ transfer: Transfer) {
        let waiting = Set(transfer.parts.filter { $0.value == 0 }.map(\.key))
        guard !waiting.isEmpty else { return }
        waiting.forEach { transfer.parts.removeValue(forKey: $0) }
        cancelParts(waiting)
        if transfer.parts.isEmpty { carryOn(transfer) }
    }

    private func cancelParts(_ identifiers: Set<Int>) {
        guard !identifiers.isEmpty, let session = partsSessionStorage else { return }
        session.getAllTasks { tasks in
            for task in tasks where identifiers.contains(task.taskIdentifier) { task.cancel() }
        }
    }

    private func partFinished(_ task: URLSessionDownloadTask, at location: URL) {
        guard let label = Self.label(of: task) else { return }
        // A part that was cancelled a moment too late still holds good bytes,
        // but only a running transfer may write: the folder may be gone.
        guard let transfer = transfers[label.item] ?? relaunchedTransfer(label, task: task),
              let response = task.response as? HTTPURLResponse else { return }
        if let failure = DirectDownloadRules.classifyResponse(
            statusCode: response.statusCode,
            url: transfer.request.url ?? URL(fileURLWithPath: "/"),
            contentType: response.value(forHTTPHeaderField: "Content-Type")
        ) {
            guard transfer.parts[task.taskIdentifier] != nil else { return }
            fail(transfer, .wire(failure), isTransient: Self.isBusy(response.statusCode))
            return
        }
        guard let partial = partial(for: label.item) else { return }
        guard response.statusCode == 206,
              let range = Self.contentRange(of: response),
              range.from == label.from, range.total == partial.totalBytes else {
            if transfer.parts[task.taskIdentifier] != nil { startWhole(transfer) }
            return
        }
        do {
            try partial.write(contentsOf: location, at: label.from)
            try partial.save()
        } catch {
            fail(transfer, Self.saveFailure, isTransient: false)
        }
    }

    /// A part finished while Vesper wasn't running, and reports in first thing
    /// after launch.
    private func relaunchedTransfer(_ label: PartLabel, task: URLSessionTask) -> Transfer? {
        guard !didAdoptParts, partial(for: label.item) != nil,
              let transfer = adoptedTransfer(label, request: task.originalRequest) else { return nil }
        transfer.parts[task.taskIdentifier] = 0
        return transfer
    }

    private func adoptedTransfer(_ label: PartLabel, request: URLRequest?) -> Transfer? {
        if let known = transfers[label.item] { return known }
        guard var request else { return nil }
        request.setValue(nil, forHTTPHeaderField: "Range")
        let created = Transfer(itemID: label.item, taskID: makeTaskID(), request: request)
        transfers[label.item] = created
        return created
    }

    private func partEnded(_ task: URLSessionTask, error: Error?) {
        if !didAdoptParts { partsEndedEarly.insert(task.taskIdentifier) }
        guard let label = Self.label(of: task),
              let transfer = transfers[label.item],
              transfer.parts.removeValue(forKey: task.taskIdentifier) != nil else { return }
        if error != nil { transfer.partFailed = true }
        // Until every running part is known, `adoptParts` decides what is next.
        guard didAdoptParts, transfer.parts.isEmpty else { return }
        if transfer.partFailed, partial(for: label.item)?.isComplete != true {
            transfer.partFailed = false
            fail(transfer, .network("The network connection was lost. Try again."), isTransient: true)
        } else {
            carryOn(transfer)
        }
    }

    /// Finds the parts an earlier run of Vesper left with the system.
    private func adoptParts() async {
        let session: URLSession? = await onWork {
            guard !self.didAdoptParts else { return nil }
            return self.partsSession()
        }
        guard let session else { return }
        let tasks = await session.allTasks
        await onWork {
            guard !self.didAdoptParts else { return }
            self.didAdoptParts = true
            for task in tasks where task.state != .canceling {
                guard !self.partsEndedEarly.contains(task.taskIdentifier),
                      let label = Self.label(of: task),
                      let transfer = self.adoptedTransfer(label, request: task.originalRequest) else { continue }
                transfer.parts[task.taskIdentifier] = task.countOfBytesReceived
            }
            self.partsEndedEarly.removeAll()
            for transfer in Array(self.transfers.values) where transfer.liveTask == nil {
                if transfer.parts.isEmpty {
                    self.carryOn(transfer)
                } else if !self.mayBeSuspended {
                    self.takeBack(transfer)
                }
            }
        }
    }

    // MARK: - State

    private func liveSession() -> URLSession {
        if let liveSessionStorage { return liveSessionStorage }
        let created = URLSession(configuration: liveConfiguration, delegate: self, delegateQueue: delegateQueue)
        liveSessionStorage = created
        return created
    }

    private func partsSession() -> URLSession {
        if let partsSessionStorage { return partsSessionStorage }
        let created = URLSession(configuration: partsConfiguration, delegate: self, delegateQueue: delegateQueue)
        partsSessionStorage = created
        return created
    }

    private func makeTaskID() -> Int {
        nextTaskID += 1
        return nextTaskID
    }

    private func stop(_ itemID: String) {
        guard let transfer = transfers.removeValue(forKey: itemID) else { return }
        stopLive(transfer)
        cancelParts(Set(transfer.parts.keys))
        transfer.parts.removeAll()
    }

    private func destination(for itemID: String) -> DirectDownloadDestination? {
        destinations[itemID] ?? resolver?(itemID)
    }

    private func partial(for itemID: String) -> PartialDownload? {
        if let open = partials[itemID] { return open }
        guard let destination = destination(for: itemID),
              let loaded = PartialDownload.load(in: destination.directory) else { return nil }
        partials[itemID] = loaded
        return loaded
    }

    private func release(_ itemID: String) {
        partials.removeValue(forKey: itemID)?.close()
    }

    private func discardPartial(_ itemID: String) {
        partials.removeValue(forKey: itemID)?.discard()
    }

    private func downloadedBytes(of transfer: Transfer) -> Int64 {
        (partial(for: transfer.itemID)?.savedBytes ?? 0) + transfer.parts.values.reduce(0, +)
    }

    private func reportProgress(_ transfer: Transfer) {
        let now = Date()
        guard now.timeIntervalSince(transfer.lastProgress) >= 0.2 else { return }
        transfer.lastProgress = now
        whole.emit(.progress(
            itemID: transfer.itemID,
            taskID: transfer.taskID,
            downloadedBytes: downloadedBytes(of: transfer),
            totalBytes: partial(for: transfer.itemID)?.totalBytes,
            timestamp: now
        ))
    }

    private func onWork<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            work.async { continuation.resume(with: Result { try body() }) }
        }
    }

    private func onWork<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            work.async { continuation.resume(returning: body()) }
        }
    }

    private func setWholeTaskID(_ taskID: Int?, for itemID: String) {
        handlerLock.withLock { wholeTaskIDs[itemID] = taskID }
    }

    private func wholeTaskID(for itemID: String) -> Int? {
        handlerLock.withLock { wholeTaskIDs[itemID] }
    }

    private func renumbered(_ event: DirectDownloadEvent) -> DirectDownloadEvent {
        guard event.taskID < Self.firstTaskID, let known = wholeTaskID(for: event.itemID) else { return event }
        return event.withTaskID(known)
    }

    // MARK: - Reading answers

    static func contentRange(of response: HTTPURLResponse) -> (from: Int64, total: Int64)? {
        guard let raw = response.value(forHTTPHeaderField: "Content-Range")?.lowercased(),
              raw.hasPrefix("bytes ") else { return nil }
        let halves = raw.dropFirst("bytes ".count).split(separator: "/")
        guard halves.count == 2,
              let total = Int64(halves[1].trimmingCharacters(in: .whitespaces)), total > 0,
              let first = halves[0].split(separator: "-").first,
              let from = Int64(first.trimmingCharacters(in: .whitespaces)) else { return nil }
        return (from, total)
    }

    private static func label(of task: URLSessionTask) -> PartLabel? {
        guard let text = task.taskDescription else { return nil }
        return try? JSONDecoder().decode(PartLabel.self, from: Data(text.utf8))
    }

    /// Answers that mean "not right now".
    private static func isBusy(_ status: Int) -> Bool {
        status == 408 || status == 429 || (500...599).contains(status)
    }

    private static func isWorthRetrying(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .badURL, .unsupportedURL, .httpTooManyRedirects, .userAuthenticationRequired,
             .appTransportSecurityRequiresSecureConnection:
            return false
        default:
            return true
        }
    }
}

// MARK: - URLSession delegates

extension ResumableDirectDownloadTransport: URLSessionDataDelegate, URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var request = request
        for header in ["Range", "Accept-Encoding"] {
            request.setValue(
                task.originalRequest?.value(forHTTPHeaderField: header),
                forHTTPHeaderField: header
            )
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let transfer = liveTransfer(for: dataTask), let response = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        completionHandler(accept(response, for: transfer) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = liveTransfer(for: dataTask) else { return }
        receive(data, for: transfer)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if task is URLSessionDownloadTask {
            partEnded(task, error: error)
        } else if let transfer = liveTransfer(for: task) {
            liveEnded(transfer, error: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let label = Self.label(of: downloadTask),
              let transfer = transfers[label.item],
              transfer.parts[downloadTask.taskIdentifier] != nil,
              (downloadTask.response as? HTTPURLResponse)?.statusCode == 206 else { return }
        transfer.parts[downloadTask.taskIdentifier] = totalBytesWritten
        reportProgress(transfer)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        partFinished(downloadTask, at: location)
        // Its bytes are in the partial file now; don't count them twice.
        if let label = Self.label(of: downloadTask),
           let transfer = transfers[label.item],
           transfer.parts[downloadTask.taskIdentifier] != nil {
            transfer.parts[downloadTask.taskIdentifier] = 0
            reportProgress(transfer)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let completion = partsCompletionHandler else { return }
        partsCompletionHandler = nil
        whole.whenEventsAreDelivered(completion)
    }
}
