import Foundation

/// A size-capped, automatically evicted pool entry of temporary torrent data
/// retained to speed up playback and resumption. Shared device-wide.
public struct StreamCacheEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var titleID: String
    public var episodeID: String?
    public var infoHash: String
    public var fileIndex: Int
    public var fileName: String
    public var sizeBytes: Int64
    public var directoryPath: String
    public var createdAt: Date
    public var lastAccessedAt: Date

    public init(
        id: String? = nil,
        titleID: String,
        episodeID: String? = nil,
        infoHash: String,
        fileIndex: Int,
        fileName: String,
        sizeBytes: Int64,
        directoryPath: String,
        createdAt: Date = Date(),
        lastAccessedAt: Date = Date()
    ) {
        self.id = id ?? "\(infoHash):\(fileIndex)"
        self.titleID = titleID
        self.episodeID = episodeID
        self.infoHash = infoHash
        self.fileIndex = fileIndex
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.directoryPath = directoryPath
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
    }
}

public enum DownloadState: String, Codable, Sendable, CaseIterable, Hashable {
    case queued
    case downloading
    case paused
    case completed
    case failed
}

/// A Title or Episode explicitly saved by the viewer for persistent offline
/// playback that is never auto-evicted. Shared device-wide.
public struct DownloadItem: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var titleID: String
    public var episodeID: String?
    public var displayName: String
    public var infoHash: String?
    public var magnetURI: String?
    public var fileIndex: Int?
    public var outputPath: String
    public var totalBytes: Int64
    public var downloadedBytes: Int64
    public var state: DownloadState
    public var createdAt: Date
    public var completedAt: Date?
    public var errorMessage: String?
    /// Why a queued Download is waiting, such as P2P safety rules.
    public var waitingReason: String?

    public var progressFraction: Double {
        guard totalBytes > 0 else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(downloadedBytes) / Double(totalBytes)))
    }

    public init(
        id: String? = nil,
        titleID: String,
        episodeID: String? = nil,
        displayName: String,
        infoHash: String? = nil,
        magnetURI: String? = nil,
        fileIndex: Int? = nil,
        outputPath: String,
        totalBytes: Int64 = 0,
        downloadedBytes: Int64 = 0,
        state: DownloadState = .queued,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        errorMessage: String? = nil,
        waitingReason: String? = nil
    ) {
        self.id = id ?? "\(titleID):\(episodeID ?? displayName)"
        self.titleID = titleID
        self.episodeID = episodeID
        self.displayName = displayName
        self.infoHash = infoHash
        self.magnetURI = magnetURI
        self.fileIndex = fileIndex
        self.outputPath = outputPath
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.state = state
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.errorMessage = errorMessage
        self.waitingReason = waitingReason
    }
}
