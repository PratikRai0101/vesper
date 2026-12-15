import Foundation

public enum SkipSegmentKind: String, Codable, Sendable, CaseIterable, Hashable {
    case intro
    case recap
    case outro
}

/// A timestamped range inside a Title or Episode offered for one-tap or
/// automatic skipping.
public struct SkipSegment: Codable, Sendable, Identifiable, Hashable {
    public var kind: SkipSegmentKind
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var source: String?
    /// The `Title.id` or `Episode.id` this segment belongs to.
    public var targetID: String?
    public var confidence: Double?

    public var id: String {
        let target = targetID ?? "unknown"
        let startMS = Int((startTime * 1000).rounded())
        let endMS = Int((endTime * 1000).rounded())
        return "\(target):\(kind.rawValue):\(startMS)-\(endMS)"
    }

    public var duration: TimeInterval { max(0, endTime - startTime) }
    public var isValid: Bool { startTime >= 0 && endTime > startTime }

    public init(
        kind: SkipSegmentKind,
        startTime: TimeInterval,
        endTime: TimeInterval,
        source: String? = nil,
        targetID: String? = nil,
        confidence: Double? = nil
    ) {
        self.kind = kind
        self.startTime = startTime
        self.endTime = endTime
        self.source = source
        self.targetID = targetID
        self.confidence = confidence
    }
}
