import Foundation
import XCTest
@testable import Vesper

/// Deterministic transport double. Tests drive progress, completion, failure,
/// pause/resume and "still running after restart" states by hand.
final class FakeDirectDownloadTransport: DirectDownloadTransport, @unchecked Sendable {
    struct StartCall {
        var itemID: String
        var taskID: Int
        var request: URLRequest
        var resumeData: Data?
    }

    private let lock = NSLock()
    private var handler: DirectDownloadEventHandler?
    private var destinations: [String: DirectDownloadDestination] = [:]
    private var running: [String: DirectDownloadActiveTask] = [:]
    private var startCallsStorage: [StartCall] = []
    private var pausedCalls: [String] = []
    private var cancelledCalls: [String] = []
    private var activeTasksCalls = 0
    private var nextTaskID = 0
    private var _startError: Error?
    private var _pauseHandler: ((String, DirectDownloadActiveTask?) -> DirectDownloadPauseOutcome)?
    private var _pauseAsyncHandler: ((String, DirectDownloadActiveTask?) async -> DirectDownloadPauseOutcome)?
    private var _activeTasksHook: (@Sendable () -> Void)?

    var startError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _startError }
        set { lock.lock(); _startError = newValue; lock.unlock() }
    }

    /// Called when `pause(itemID:)` runs. Default returns no resume data.
    var pauseHandler: ((String, DirectDownloadActiveTask?) -> DirectDownloadPauseOutcome)? {
        get { lock.lock(); defer { lock.unlock() }; return _pauseHandler }
        set { lock.lock(); _pauseHandler = newValue; lock.unlock() }
    }

    var pauseAsyncHandler: ((String, DirectDownloadActiveTask?) async -> DirectDownloadPauseOutcome)? {
        get { lock.lock(); defer { lock.unlock() }; return _pauseAsyncHandler }
        set { lock.lock(); _pauseAsyncHandler = newValue; lock.unlock() }
    }

    /// Runs once after the next `activeTasks()` call returns its snapshot.
    var activeTasksHook: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _activeTasksHook }
        set { lock.lock(); _activeTasksHook = newValue; lock.unlock() }
    }

    var eventHandler: DirectDownloadEventHandler? {
        get { lock.lock(); defer { lock.unlock() }; return handler }
        set { lock.lock(); handler = newValue; lock.unlock() }
    }

    var startCalls: [StartCall] {
        lock.lock(); defer { lock.unlock() }
        return startCallsStorage
    }

    var pausedItemIDs: [String] {
        lock.lock(); defer { lock.unlock() }
        return pausedCalls
    }

    var cancelledItemIDs: [String] {
        lock.lock(); defer { lock.unlock() }
        return cancelledCalls
    }

    func destination(for itemID: String) -> DirectDownloadDestination? {
        lock.lock(); defer { lock.unlock() }
        return destinations[itemID]
    }

    var currentActiveTasks: [DirectDownloadActiveTask] {
        lock.lock(); defer { lock.unlock() }
        return Array(running.values).sorted { $0.itemID < $1.itemID }
    }

    var activeTasksQueryCount: Int {
        lock.lock(); defer { lock.unlock() }
        return activeTasksCalls
    }

    private var _suspensionRisks: [Bool] = []
    var suspensionRisks: [Bool] {
        lock.lock(); defer { lock.unlock() }
        return _suspensionRisks
    }

    func setMayBeSuspended(_ value: Bool) {
        lock.lock()
        _suspensionRisks.append(value)
        lock.unlock()
    }

    func registerDestination(_ destination: DirectDownloadDestination) {
        lock.lock()
        destinations[destination.itemID] = destination
        lock.unlock()
    }

    func unregisterDestination(itemID: String) {
        lock.lock()
        destinations.removeValue(forKey: itemID)
        lock.unlock()
    }

    func start(itemID: String, request: URLRequest, resumeData: Data?) async throws -> Int {
        lock.lock()
        let error = _startError
        let hasDestination = destinations[itemID] != nil
        var taskID = 0
        if error == nil && hasDestination {
            nextTaskID += 1
            taskID = nextTaskID
            startCallsStorage.append(StartCall(
                itemID: itemID,
                taskID: taskID,
                request: request,
                resumeData: resumeData
            ))
            running[itemID] = DirectDownloadActiveTask(
                itemID: itemID,
                taskID: taskID,
                downloadedBytes: 0,
                totalBytes: nil
            )
        }
        lock.unlock()
        if let error { throw error }
        guard hasDestination else { throw DirectDownloadTransportError.missingDestination }
        return taskID
    }

    func pause(itemID: String) async -> DirectDownloadPauseOutcome {
        lock.lock()
        let task = running.removeValue(forKey: itemID)
        let handler = _pauseHandler
        let asyncHandler = _pauseAsyncHandler
        pausedCalls.append(itemID)
        lock.unlock()
        if let asyncHandler {
            return await asyncHandler(itemID, task)
        }
        return handler?(itemID, task) ?? DirectDownloadPauseOutcome(
            resumeData: nil,
            downloadedBytes: task?.downloadedBytes ?? 0,
            totalBytes: task?.totalBytes
        )
    }

    func cancel(itemID: String) async {
        lock.lock()
        running.removeValue(forKey: itemID)
        cancelledCalls.append(itemID)
        lock.unlock()
    }

    func activeTasks() async -> [DirectDownloadActiveTask] {
        lock.lock()
        activeTasksCalls += 1
        let tasks = Array(running.values)
        let hook = _activeTasksHook
        _activeTasksHook = nil
        lock.unlock()
        hook?()
        return tasks
    }

    func invalidate() {}

    // MARK: - Test controls

    func simulateRunningTask(
        itemID: String,
        downloadedBytes: Int64,
        totalBytes: Int64? = nil,
        state: DirectDownloadTaskState = .running
    ) {
        lock.lock()
        let taskID: Int
        if let existing = running[itemID] {
            taskID = existing.taskID
        } else {
            nextTaskID += 1
            taskID = nextTaskID
        }
        running[itemID] = DirectDownloadActiveTask(
            itemID: itemID,
            taskID: taskID,
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes,
            state: state
        )
        lock.unlock()
    }

    func emitProgress(
        itemID: String,
        taskID: Int? = nil,
        downloadedBytes: Int64,
        totalBytes: Int64?,
        timestamp: Date = Date()
    ) async {
        lock.lock()
        let resolvedTaskID = taskID ?? running[itemID]?.taskID ?? 0
        if let explicit = taskID, var task = running[itemID], task.taskID == explicit {
            task.downloadedBytes = downloadedBytes
            task.totalBytes = totalBytes
            running[itemID] = task
        } else if taskID == nil, var task = running[itemID] {
            task.downloadedBytes = downloadedBytes
            task.totalBytes = totalBytes
            running[itemID] = task
        }
        let currentHandler = handler
        lock.unlock()
        await currentHandler?(.progress(
            itemID: itemID,
            taskID: resolvedTaskID,
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes,
            timestamp: timestamp
        ))
    }

    func complete(
        itemID: String,
        taskID: Int? = nil,
        data: Data,
        fileName: String? = nil
    ) async {
        lock.lock()
        let destination = destinations[itemID]
        let currentHandler = handler
        let resolvedTaskID = taskID ?? running[itemID]?.taskID ?? 0
        if taskID == nil || running[itemID]?.taskID == resolvedTaskID {
            running.removeValue(forKey: itemID)
        }
        lock.unlock()
        guard let destination, let currentHandler else { return }
        let url = destination.directory.appendingPathComponent(fileName ?? "file.mp4")
        try? FileManager.default.createDirectory(
            at: destination.directory,
            withIntermediateDirectories: true
        )
        try? data.write(to: url)
        await currentHandler(.finished(
            itemID: itemID,
            taskID: resolvedTaskID,
            fileURL: url,
            totalBytes: Int64(data.count)
        ))
    }

    func fail(
        itemID: String,
        taskID: Int? = nil,
        reason: DirectDownloadFailureReason,
        wasResume: Bool = false,
        resumeData: Data? = nil,
        isTransient: Bool = false
    ) async {
        lock.lock()
        let currentHandler = handler
        let resolvedTaskID = taskID ?? running[itemID]?.taskID ?? 0
        if taskID == nil || running[itemID]?.taskID == resolvedTaskID {
            running.removeValue(forKey: itemID)
        }
        lock.unlock()
        await currentHandler?(.failed(
            itemID: itemID,
            taskID: resolvedTaskID,
            reason: reason,
            wasResume: wasResume,
            resumeData: resumeData,
            isTransient: isTransient
        ))
    }
}
