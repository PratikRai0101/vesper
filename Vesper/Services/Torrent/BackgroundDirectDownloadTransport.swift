import Foundation

/// Downloads a link as one whole file through a fixed background `URLSession`.
/// Used by `ResumableDirectDownloadTransport` for servers that can't continue a
/// file, and for Downloads an earlier version of Vesper started.
public final class BackgroundDirectDownloadTransport: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public static let sessionIdentifier = "app.vesper.ipad.direct-downloads"
    public static let shared = BackgroundDirectDownloadTransport()

    private let lock = NSLock()
    private let delegateQueue: OperationQueue
    private let configuration: URLSessionConfiguration
    private var session: URLSession?

    private var destinations: [String: DirectDownloadDestination] = [:]
    private var destinationResolver: (@Sendable (String) -> DirectDownloadDestination?)?
    private var taskItemIDs: [Int: String] = [:]
    private var pausingTaskIDs: Set<Int> = []
    private var cancelledTaskIDs: Set<Int> = []
    private var startedWithResume: Set<Int> = []
    private var failedTaskIDs: Set<Int> = []
    private var finishedTaskIDs: Set<Int> = []

    private var handlerStorage: DirectDownloadEventHandler?
    private var pendingEvents: [DirectDownloadEvent] = []
    private var eventTail: Task<Void, Never>?
    private var outstandingEvents = 0

    private var backgroundCompletionHandler: (() -> Void)?
    private var backgroundEventsFinished = false
    private var deliveredHandlers: [() -> Void] = []

    public var eventHandler: DirectDownloadEventHandler? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return handlerStorage
        }
        set {
            lock.lock()
            handlerStorage = newValue
            if let newValue {
                let waiting = pendingEvents
                pendingEvents.removeAll()
                for event in waiting {
                    enqueueDeliveryLocked(event, handler: newValue)
                }
            }
            lock.unlock()
            completeBackgroundEventsIfReady()
        }
    }

    public static func makeBackgroundConfiguration(
        identifier: String = sessionIdentifier
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        configuration.httpMaximumConnectionsPerHost = 3
        return configuration
    }

    public init(configuration: URLSessionConfiguration? = nil) {
        let queue = OperationQueue()
        queue.name = "app.vesper.direct-download-delegate"
        queue.maxConcurrentOperationCount = 1
        self.delegateQueue = queue
        self.configuration = configuration ?? Self.makeBackgroundConfiguration()
        super.init()
    }

    private func sessionLocked() -> URLSession {
        if let session { return session }
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        session = created
        return created
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    var hasCreatedSession: Bool {
        withLock { session != nil }
    }

    public func handleBackgroundEvents(completionHandler: @escaping () -> Void) {
        lock.lock()
        backgroundCompletionHandler = completionHandler
        backgroundEventsFinished = false
        _ = sessionLocked()
        lock.unlock()
    }

    public func invalidate() {
        lock.lock()
        let active = session
        session = nil
        lock.unlock()
        active?.invalidateAndCancel()
    }

    // MARK: - DirectDownloadTransport

    public func registerDestination(_ destination: DirectDownloadDestination) {
        lock.lock()
        destinations[destination.itemID] = destination
        lock.unlock()
    }

    public func unregisterDestination(itemID: String) {
        lock.lock()
        destinations.removeValue(forKey: itemID)
        lock.unlock()
    }

    public func setDestinationResolver(
        _ resolver: @escaping @Sendable (String) -> DirectDownloadDestination?
    ) {
        lock.lock()
        destinationResolver = resolver
        lock.unlock()
    }

    public func start(itemID: String, request: URLRequest, resumeData: Data?) async throws -> Int {
        let (hasDestination, session) = withLock {
            (destinations[itemID] != nil, sessionLocked())
        }
        guard hasDestination else {
            throw DirectDownloadTransportError.missingDestination
        }

        let task: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: request)
        }
        let taskID = withLock { () -> Int in
            task.taskDescription = itemID
            taskItemIDs[task.taskIdentifier] = itemID
            if resumeData?.isEmpty == false {
                startedWithResume.insert(task.taskIdentifier)
            }
            return task.taskIdentifier
        }
        task.resume()
        return taskID
    }

    public func pause(itemID: String) async -> DirectDownloadPauseOutcome {
        let tasks = await currentTasks()
        let found: (URLSessionDownloadTask, Int64, Int64)? = withLock {
            guard let task = tasks.first(where: { task in
                (task.state == .running || task.state == .suspended)
                    && (task.taskDescription ?? taskItemIDs[task.taskIdentifier]) == itemID
            }) as? URLSessionDownloadTask else { return nil }
            pausingTaskIDs.insert(task.taskIdentifier)
            return (task, task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
        }
        guard let (task, received, expected) = found else {
            return DirectDownloadPauseOutcome()
        }

        let resumeData: Data? = await withCheckedContinuation { continuation in
            task.cancel(byProducingResumeData: { data in
                continuation.resume(returning: data)
            })
        }
        return DirectDownloadPauseOutcome(
            resumeData: resumeData,
            downloadedBytes: max(0, received),
            totalBytes: expected > 0 ? expected : nil
        )
    }

    public func cancel(itemID: String) async {
        let tasks = await currentTasks()
        let matching: [URLSessionTask] = withLock {
            let found = tasks.filter { task in
                (task.state == .running || task.state == .suspended || task.state == .canceling)
                    && (task.taskDescription ?? taskItemIDs[task.taskIdentifier]) == itemID
            }
            for task in found {
                cancelledTaskIDs.insert(task.taskIdentifier)
            }
            return found
        }
        for task in matching {
            task.cancel()
        }
    }

    public func activeTasks() async -> [DirectDownloadActiveTask] {
        let tasks = await currentTasks()
        return withLock {
            var result: [DirectDownloadActiveTask] = []
            for task in tasks {
                let state: DirectDownloadTaskState
                switch task.state {
                case .running: state = .running
                case .suspended: state = .suspended
                case .canceling: state = .canceling
                case .completed: state = .completed
                @unknown default: state = .completed
                }
                guard state.isActive else { continue }
                let itemID = task.taskDescription ?? taskItemIDs[task.taskIdentifier]
                guard let itemID, !itemID.isEmpty else { continue }
                taskItemIDs[task.taskIdentifier] = itemID
                let received = task.countOfBytesReceived
                let expected = task.countOfBytesExpectedToReceive
                result.append(
                    DirectDownloadActiveTask(
                        itemID: itemID,
                        taskID: task.taskIdentifier,
                        downloadedBytes: max(0, received),
                        totalBytes: expected > 0 ? expected : nil,
                        state: state
                    )
                )
            }
            return result
        }
    }

    /// Creates the session on first use (after launch, once the process has a
    /// bundle ID) and returns every task the system still tracks.
    private func currentTasks() async -> [URLSessionTask] {
        let active = withLock { sessionLocked() }
        return await withCheckedContinuation { continuation in
            active.getAllTasks { tasks in
                continuation.resume(returning: tasks)
            }
        }
    }

    // MARK: - Events

    /// Also delivers the events of `ResumableDirectDownloadTransport`, so both
    /// share one ordered queue that waits for the manager.
    func emit(_ event: DirectDownloadEvent) {
        lock.lock()
        outstandingEvents += 1
        if let handler = handlerStorage {
            enqueueDeliveryLocked(event, handler: handler)
        } else {
            // The app may be waking in the background before its manager has
            // registered a handler; keep the event until it does. Only progress
            // events are coalesced (newest per item); finished/failed are never
            // dropped, and the outstanding count always matches what is pending.
            if case .progress = event {
                let itemID = event.itemID
                let before = pendingEvents.count
                pendingEvents.removeAll { pending in
                    if case .progress(let pendingItemID, _, _, _, _) = pending {
                        return pendingItemID == itemID
                    }
                    return false
                }
                let removed = before - pendingEvents.count
                outstandingEvents = max(0, outstandingEvents - removed)
            }
            pendingEvents.append(event)
        }
        lock.unlock()
        completeBackgroundEventsIfReady()
    }

    private func enqueueDeliveryLocked(
        _ event: DirectDownloadEvent,
        handler: @escaping DirectDownloadEventHandler
    ) {
        let previous = eventTail
        let task = Task { [weak self] in
            _ = await previous?.value
            await handler(event)
            self?.eventFinished()
        }
        eventTail = task
    }

    private func eventFinished() {
        lock.lock()
        outstandingEvents = max(0, outstandingEvents - 1)
        lock.unlock()
        completeBackgroundEventsIfReady()
    }

    /// Calls back once every event so far has reached the manager.
    func whenEventsAreDelivered(_ handler: @escaping () -> Void) {
        lock.lock()
        deliveredHandlers.append(handler)
        lock.unlock()
        completeBackgroundEventsIfReady()
    }

    private func completeBackgroundEventsIfReady() {
        lock.lock()
        if outstandingEvents == 0, !deliveredHandlers.isEmpty {
            let handlers = deliveredHandlers
            deliveredHandlers.removeAll()
            DispatchQueue.main.async { handlers.forEach { $0() } }
        }
        guard backgroundEventsFinished, outstandingEvents == 0,
              let completion = backgroundCompletionHandler else {
            lock.unlock()
            return
        }
        backgroundCompletionHandler = nil
        backgroundEventsFinished = false
        lock.unlock()
        DispatchQueue.main.async {
            completion()
        }
    }

    // MARK: - URLSessionDownloadDelegate

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let itemID = itemID(for: downloadTask) else { return }
        let taskID = downloadTask.taskIdentifier
        lock.lock()
        let ignored = pausingTaskIDs.contains(taskID)
            || cancelledTaskIDs.contains(taskID)
            || failedTaskIDs.contains(taskID)
            || finishedTaskIDs.contains(taskID)
        lock.unlock()
        if ignored { return }

        if let response = downloadTask.response as? HTTPURLResponse {
            let url = downloadTask.originalRequest?.url
                ?? destination(for: itemID)?.originalURL
            let contentType = response.value(forHTTPHeaderField: "Content-Type")
            if let url,
               let failure = DirectDownloadRules.classifyResponse(
                   statusCode: response.statusCode,
                   url: url,
                   contentType: contentType
               ) {
                failEarly(itemID: itemID, taskID: taskID, failure: failure, task: downloadTask)
                return
            }
        }

        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        emit(.progress(
            itemID: itemID,
            taskID: taskID,
            downloadedBytes: totalBytesWritten,
            totalBytes: expected,
            timestamp: Date()
        ))
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskID = downloadTask.taskIdentifier
        guard let itemID = itemID(for: downloadTask) else { return }
        lock.lock()
        let ignored = pausingTaskIDs.contains(taskID)
            || cancelledTaskIDs.contains(taskID)
            || failedTaskIDs.contains(taskID)
            || finishedTaskIDs.contains(taskID)
        lock.unlock()
        if ignored { return }

        guard let destination = destination(for: itemID) ?? resolveDestination(for: itemID) else {
            markFailed(taskID: taskID)
            emit(.failed(
                itemID: itemID,
                taskID: taskID,
                reason: .network("The Download's destination is unavailable."),
                wasResume: false,
                resumeData: nil,
                isTransient: false
            ))
            return
        }
        let response = downloadTask.response as? HTTPURLResponse
        let originalURL = downloadTask.originalRequest?.url ?? destination.originalURL
        let contentType = response?.value(forHTTPHeaderField: "Content-Type")
        let statusCode = response?.statusCode ?? 200
        if let failure = DirectDownloadRules.classifyResponse(
            statusCode: statusCode,
            url: originalURL,
            contentType: contentType
        ) {
            markFailed(taskID: taskID)
            emit(.failed(
                itemID: itemID,
                taskID: taskID,
                reason: .wire(failure),
                wasResume: wasStartedWithResume(taskID: taskID),
                resumeData: nil,
                isTransient: false
            ))
            return
        }
        if let failure = DirectDownloadRules.validateFinishedFile(at: location) {
            markFailed(taskID: taskID)
            emit(.failed(
                itemID: itemID,
                taskID: taskID,
                reason: .wire(failure),
                wasResume: wasStartedWithResume(taskID: taskID),
                resumeData: nil,
                isTransient: false
            ))
            return
        }

        let fileName = DirectDownloadRules.resolvedFileName(
            response: response,
            url: originalURL,
            displayName: destination.displayName,
            streamTitle: destination.streamTitle
        )
        let fileManager = FileManager.default
        let finalURL = destination.directory.appendingPathComponent(fileName, isDirectory: false)
        do {
            try fileManager.createDirectory(
                at: destination.directory,
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: finalURL.path) {
                try fileManager.removeItem(at: finalURL)
            }
            try fileManager.moveItem(at: location, to: finalURL)
        } catch {
            markFailed(taskID: taskID)
            emit(.failed(
                itemID: itemID,
                taskID: taskID,
                reason: .network("Could not save the downloaded file. Check free space and try again."),
                wasResume: false,
                resumeData: nil,
                isTransient: false
            ))
            return
        }
        let size = ((try? fileManager.attributesOfItem(atPath: finalURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        lock.lock()
        finishedTaskIDs.insert(taskID)
        lock.unlock()
        emit(.finished(itemID: itemID, taskID: taskID, fileURL: finalURL, totalBytes: size))
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let taskID = task.taskIdentifier
        let itemID = itemID(for: task)
        lock.lock()
        let wasResumed = startedWithResume.remove(taskID) != nil
        let pausing = pausingTaskIDs.remove(taskID) != nil
        let cancelled = cancelledTaskIDs.remove(taskID) != nil
        let failed = failedTaskIDs.remove(taskID) != nil
        let finished = finishedTaskIDs.remove(taskID) != nil
        taskItemIDs.removeValue(forKey: taskID)
        lock.unlock()
        guard let itemID, !pausing, !cancelled, !failed, !finished else { return }

        if let error {
            let resumeData = (error as NSError).userInfo["NSURLSessionDownloadTaskResumeData"] as? Data
            let transient = Self.isTransient(error)
            if wasResumed && !transient {
                emit(.failed(
                    itemID: itemID,
                    taskID: taskID,
                    reason: .resumeFailed(Self.plainMessage(for: error)),
                    wasResume: true,
                    resumeData: resumeData,
                    isTransient: false
                ))
            } else {
                emit(.failed(
                    itemID: itemID,
                    taskID: taskID,
                    reason: .network(Self.plainMessage(for: error)),
                    wasResume: wasResumed,
                    resumeData: resumeData,
                    isTransient: transient
                ))
            }
            return
        }
        emit(.failed(
            itemID: itemID,
            taskID: taskID,
            reason: .network("The Download finished without a file. Try again."),
            wasResume: false,
            resumeData: nil,
            isTransient: false
        ))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        backgroundEventsFinished = true
        lock.unlock()
        completeBackgroundEventsIfReady()
    }

    // MARK: - Helpers

    private func failEarly(
        itemID: String,
        taskID: Int,
        failure: DirectDownloadWireFailure,
        task: URLSessionTask
    ) {
        lock.lock()
        if failedTaskIDs.contains(taskID) {
            lock.unlock()
            return
        }
        failedTaskIDs.insert(taskID)
        let wasResumed = startedWithResume.contains(taskID)
        lock.unlock()
        emit(.failed(
            itemID: itemID,
            taskID: taskID,
            reason: .wire(failure),
            wasResume: wasResumed,
            resumeData: nil,
            isTransient: false
        ))
        task.cancel()
    }

    private func markFailed(taskID: Int) {
        lock.lock()
        failedTaskIDs.insert(taskID)
        lock.unlock()
    }

    private func wasStartedWithResume(taskID: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return startedWithResume.contains(taskID)
    }

    private func itemID(for task: URLSessionTask) -> String? {
        if let description = task.taskDescription, !description.isEmpty {
            return description
        }
        lock.lock()
        defer { lock.unlock() }
        return taskItemIDs[task.taskIdentifier]
    }

    private func destination(for itemID: String) -> DirectDownloadDestination? {
        lock.lock()
        defer { lock.unlock() }
        return destinations[itemID]
    }

    private func resolveDestination(for itemID: String) -> DirectDownloadDestination? {
        lock.lock()
        let resolver = destinationResolver
        let existing = destinations[itemID]
        lock.unlock()
        if let existing { return existing }
        guard let resolver, let resolved = resolver(itemID) else { return nil }
        lock.lock()
        destinations[itemID] = resolved
        lock.unlock()
        return resolved
    }

    static func isTransient(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost,
             .timedOut,
             .notConnectedToInternet,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .cancelled,
             .backgroundSessionWasDisconnected:
            return true
        default:
            return false
        }
    }

    static func plainMessage(for error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "Download failed. Check your connection and try again."
        }
        switch urlError.code {
        case .notConnectedToInternet:
            return "No internet connection. Check your connection and try again."
        case .timedOut:
            return "The Download timed out. Try again."
        case .networkConnectionLost:
            return "The network connection was lost. Try again."
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return "Could not connect to the download server. Try again."
        case .cancelled:
            return "The Download was stopped. Try again."
        default:
            return "Download failed. Check your connection and try again."
        }
    }
}

extension BackgroundDirectDownloadTransport: DirectDownloadTransport {}
