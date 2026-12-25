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

public enum DirectDownloadTaskState: Sendable, Equatable {
    case running
    case suspended
    case canceling
    case completed

    public var isActive: Bool {
        self == .running || self == .suspended
    }
}

public struct DirectDownloadActiveTask: Sendable, Equatable {
    public var itemID: String
    public var taskID: Int
    public var downloadedBytes: Int64
    public var totalBytes: Int64?
    public var state: DirectDownloadTaskState

    public init(
        itemID: String,
        taskID: Int = 0,
        downloadedBytes: Int64,
        totalBytes: Int64? = nil,
        state: DirectDownloadTaskState = .running
    ) {
        self.itemID = itemID
        self.taskID = taskID
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
        self.state = state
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
    case progress(
        itemID: String,
        taskID: Int,
        downloadedBytes: Int64,
        totalBytes: Int64?,
        timestamp: Date
    )
    case finished(itemID: String, taskID: Int, fileURL: URL, totalBytes: Int64)
    case failed(
        itemID: String,
        taskID: Int,
        reason: DirectDownloadFailureReason,
        wasResume: Bool,
        resumeData: Data?,
        isTransient: Bool
    )

    var itemID: String {
        switch self {
        case .progress(let itemID, _, _, _, _),
             .finished(let itemID, _, _, _),
             .failed(let itemID, _, _, _, _, _):
            return itemID
        }
    }
}

public typealias DirectDownloadEventHandler = @Sendable (DirectDownloadEvent) async -> Void

/// Small seam over the background `URLSession` so tests can inject a
/// deterministic transport and the real one can be exercised against a local
/// HTTP server.
public protocol DirectDownloadTransport: AnyObject {
    var eventHandler: DirectDownloadEventHandler? { get set }
    func registerDestination(_ destination: DirectDownloadDestination)
    func unregisterDestination(itemID: String)
    func start(itemID: String, request: URLRequest, resumeData: Data?) async throws -> Int
    func pause(itemID: String) async -> DirectDownloadPauseOutcome
    func cancel(itemID: String) async
    func activeTasks() async -> [DirectDownloadActiveTask]
    func setDestinationResolver(_ resolver: @escaping @Sendable (String) -> DirectDownloadDestination?)
    func invalidate()
}

public extension DirectDownloadTransport {
    func setDestinationResolver(_ resolver: @escaping @Sendable (String) -> DirectDownloadDestination?) {}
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
