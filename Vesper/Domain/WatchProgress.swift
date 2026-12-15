import Foundation

/// The Title or Episode a Watch Progress record refers to.
public enum WatchTarget: Codable, Sendable, Hashable {
    case title(titleID: String)
    case episode(titleID: String, seasonNumber: Int, episodeNumber: Int)

    public var id: String {
        switch self {
        case .title(let titleID):
            return "title:\(titleID)"
        case .episode(let titleID, let seasonNumber, let episodeNumber):
            return "episode:\(titleID):s\(seasonNumber)e\(episodeNumber)"
        }
    }

    public var titleID: String {
        switch self {
        case .title(let titleID):
            return titleID
        case .episode(let titleID, _, _):
            return titleID
        }
    }
}

/// A Profile's playback position and completion state for a specific Title
/// or Episode, stored locally and optionally synced with Trakt or Simkl.
public struct WatchProgress: Codable, Sendable, Identifiable, Hashable {
    public var profileID: UUID
    public var target: WatchTarget
    public var positionSeconds: TimeInterval
    public var durationSeconds: TimeInterval
    public var isCompleted: Bool
    public var updatedAt: Date

    public var id: String { "\(profileID.uuidString.lowercased()):\(target.id)" }

    public var progressFraction: Double {
        guard durationSeconds > 0 else { return isCompleted ? 1 : 0 }
        return min(1, max(0, positionSeconds / durationSeconds))
    }

    public init(
        profileID: UUID,
        target: WatchTarget,
        positionSeconds: TimeInterval,
        durationSeconds: TimeInterval,
        isCompleted: Bool? = nil,
        updatedAt: Date = Date()
    ) {
        self.profileID = profileID
        self.target = target
        self.positionSeconds = max(0, positionSeconds)
        self.durationSeconds = max(0, durationSeconds)
        if let isCompleted {
            self.isCompleted = isCompleted
        } else if durationSeconds > 0 {
            self.isCompleted = positionSeconds >= durationSeconds * 0.9
        } else {
            self.isCompleted = false
        }
        self.updatedAt = updatedAt
    }
}
