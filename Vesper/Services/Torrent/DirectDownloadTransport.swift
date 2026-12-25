import Foundation
import UIKit

/// Where the delegate should place a completed direct Download. Registered
/// before a task starts so the file can be moved inside the delegate callback.
public struct DirectDownloadDestination: Sendable, Equatable {
    public var itemID: String
    public var directory: URL
    public var displayName: String
    public var originalURL: URL
    public var streamTitle: String?

    public init(
        itemID: String,
        directory: URL,
        displayName: String,
        originalURL: URL,
        streamTitle: String? = nil
    ) {
        self.itemID = itemID
        self.directory = directory
        self.displayName = displayName
        self.originalURL = originalURL
        self.streamTitle = streamTitle
    }
}

public struct DirectDownloadPauseOutcome: Sendable, Equatable {
    public var resumeData: Data?
    public var downloadedBytes: Int64
    public var totalBytes: Int64?

    public init(resumeData: Data? = nil, downloadedBytes: Int64 = 0, totalBytes: Int64? = nil) {
        self.resumeData = resumeData
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }
}

public struct DirectDownloadActiveTask: Sendable, Equatable {
    public var itemID: String
    public var downloadedBytes: Int64
    public var totalBytes: Int64?

    public init(itemID: String, downloadedBytes: Int64, totalBytes: Int64? = nil) {
        self.itemID = itemID
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }
}

public enum DirectDownloadFailureReason: Sendable, Equatable {
    case wire(DirectDownloadWireFailure)
    case resumeFailed(String)
    case network(String)

    public var message: String {
        switch self {
        case .wire(let failure):
            return failure.message
        case .resumeFailed:
            return "The Download could not continue."
        case .network(let message):
            return message
        }
    }

    public var isExpiredLink: Bool {
        if case .wire(.expiredLink) = self { return true }
        return false
    }

    public var isResumeFailure: Bool {
        if case .resumeFailed = self { return true }
        return false
    }
}

public enum DirectDownloadEvent: Sendable {
    case progress(itemID: String, downloadedBytes: Int64, totalBytes: Int64?, timestamp: Date)
    case finished(itemID: String, fileURL: URL, totalBytes: Int64)
    case failed(itemID: String, reason: DirectDownloadFailureReason, wasResume: Bool)
}

public typealias DirectDownloadEventHandler = @Sendable (DirectDownloadEvent) async -> Void

/// Small seam over the background `URLSession` so tests can inject a
/// deterministic transport and the real one can be exercised against a local
/// HTTP server.
public protocol DirectDownloadTransport: AnyObject {
    var eventHandler: DirectDownloadEventHandler? { get set }
    func registerDestination(_ destination: DirectDownloadDestination)
    func unregisterDestination(itemID: String)
    func start(itemID: String, request: URLRequest, resumeData: Data?) async throws
    func pause(itemID: String) async -> DirectDownloadPauseOutcome
    func cancel(itemID: String) async
    func activeTasks() async -> [DirectDownloadActiveTask]
    func invalidate()
}

public extension DirectDownloadTransport {
    func invalidate() {}
}

public enum DirectDownloadTransportError: Error, LocalizedError, Equatable {
    case missingDestination

    public var errorDescription: String? {
        switch self {
        case .missingDestination:
            return "The Download could not be started."
        }
    }
}

/// Production transport backed by one fixed background `URLSession`.
public final class BackgroundDirectDownloadTransport: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public static let sessionIdentifier = "app.vesper.ipad.direct-downloads"
    public static let shared = BackgroundDirectDownloadTransport()

    private let lock = NSLock()
    private let delegateQueue: OperationQueue
    private let configuration: URLSessionConfiguration
    private var session: URLSession?

    private var destinations: [String: DirectDownloadDestination] = [:]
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

    public var eventHandler: DirectDownloadEventHandler? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return handlerStorage
        }
        set {
            lock.lock()
            handlerStorage = newValue
            let waiting = pendingEvents
            pendingEvents.removeAll()
            if let newValue {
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

    /// Creates the `URLSession` after the app has registered its bundle ID.
    /// Creating a background session during `App.init` runs too early for
    /// `nsurlsessiond`, which then rejects the process as having no bundle ID.
    public func activate() {
        lock.lock()
        _ = sessionLocked()
        lock.unlock()
    }

    private func sessionLocked() -> URLSession {
        if let session { return session }
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        session = created
        return created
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

    public func start(itemID: String, request: URLRequest, resumeData: Data?) async throws {
        lock.lock()
        let hasDestination = destinations[itemID] != nil
        let session = sessionLocked()
        lock.unlock()
        guard hasDestination else {
            throw DirectDownloadTransportError.missingDestination
        }

        let task: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: request)
        }
        lock.lock()
        task.taskDescription = itemID
        taskItemIDs[task.taskIdentifier] = itemID
        if resumeData?.isEmpty == false {
            startedWithResume.insert(task.taskIdentifier)
        }
        lock.unlock()
        task.resume()
    }

    public func pause(itemID: String) async -> DirectDownloadPauseOutcome {
        let tasks = await currentTasks()
        lock.lock()
        let task = tasks.first { task in
            (task.taskDescription ?? taskItemIDs[task.taskIdentifier]) == itemID
        } as? URLSessionDownloadTask
        guard let task else {
            lock.unlock()
            return DirectDownloadPauseOutcome()
        }
        let taskID = task.taskIdentifier
        pausingTaskIDs.insert(taskID)
        let received = task.countOfBytesReceived
        let expected = task.countOfBytesExpectedToReceive
        lock.unlock()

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
        lock.lock()
        let matching = tasks.filter { task in
            (task.taskDescription ?? taskItemIDs[task.taskIdentifier]) == itemID
        }
        for task in matching {
            cancelledTaskIDs.insert(task.taskIdentifier)
        }
        lock.unlock()
        for task in matching {
            task.cancel()
        }
    }

    public func activeTasks() async -> [DirectDownloadActiveTask] {
        let tasks = await currentTasks()
        var result: [DirectDownloadActiveTask] = []
        lock.lock()
        for task in tasks {
            let itemID = task.taskDescription ?? taskItemIDs[task.taskIdentifier]
            guard let itemID, !itemID.isEmpty else { continue }
            taskItemIDs[task.taskIdentifier] = itemID
            let received = task.countOfBytesReceived
            let expected = task.countOfBytesExpectedToReceive
            result.append(
                DirectDownloadActiveTask(
                    itemID: itemID,
                    downloadedBytes: max(0, received),
                    totalBytes: expected > 0 ? expected : nil
                )
            )
        }
        lock.unlock()
        return result
    }

    private func currentTasks() async -> [URLSessionTask] {
        lock.lock()
        let active = session
        lock.unlock()
        guard let active else { return [] }
        return await withCheckedContinuation { continuation in
            active.getAllTasks { tasks in
                continuation.resume(returning: tasks)
            }
        }
    }

    // MARK: - Events

    private func emit(_ event: DirectDownloadEvent) {
        lock.lock()
        outstandingEvents += 1
        if let handler = handlerStorage {
            enqueueDeliveryLocked(event, handler: handler)
        } else {
            // The app may be waking in the background before its manager has
            // registered a handler; keep the event until it does.
            if pendingEvents.count >= 512 {
                pendingEvents.removeFirst()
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

    private func completeBackgroundEventsIfReady() {
        lock.lock()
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

        guard let destination = destination(for: itemID) else {
            markFailed(taskID: taskID)
            emit(.failed(
                itemID: itemID,
                reason: .network("The Download's destination is unavailable."),
                wasResume: false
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
                reason: .wire(failure),
                wasResume: wasStartedWithResume(taskID: taskID)
            ))
            return
        }
        if let failure = DirectDownloadRules.validateFinishedFile(at: location) {
            markFailed(taskID: taskID)
            emit(.failed(
                itemID: itemID,
                reason: .wire(failure),
                wasResume: wasStartedWithResume(taskID: taskID)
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
                reason: .network("Could not save the downloaded file. Check free space and try again."),
                wasResume: false
            ))
            return
        }
        let size = ((try? fileManager.attributesOfItem(atPath: finalURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
        lock.lock()
        finishedTaskIDs.insert(taskID)
        lock.unlock()
        emit(.finished(itemID: itemID, fileURL: finalURL, totalBytes: size))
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
            if wasResumed {
                emit(.failed(
                    itemID: itemID,
                    reason: .resumeFailed(Self.plainMessage(for: error)),
                    wasResume: true
                ))
            } else {
                emit(.failed(
                    itemID: itemID,
                    reason: .network(Self.plainMessage(for: error)),
                    wasResume: false
                ))
            }
            return
        }
        emit(.failed(
            itemID: itemID,
            reason: .network("The Download finished without a file. Try again."),
            wasResume: false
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
        emit(.failed(itemID: itemID, reason: .wire(failure), wasResume: wasResumed))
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
