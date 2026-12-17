import CoreGraphics
import Foundation
import UIKit

/// A decoded embedded subtitle part normalised for Vesper's overlay.
public struct EmbeddedSubtitlePart: Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String?
    public var image: UIImage?
    public var origin: CGPoint
    public var referenceSize: CGSize

    public init(
        start: TimeInterval,
        end: TimeInterval,
        rawText: String? = nil,
        image: UIImage? = nil,
        origin: CGPoint = .zero,
        referenceSize: CGSize = .zero
    ) {
        self.start = start
        self.end = end
        self.image = image
        self.origin = origin
        self.referenceSize = referenceSize
        let cleaned = rawText.map { SubtitleParser.stripTags($0) } ?? ""
        self.text = cleaned.isEmpty ? nil : cleaned
    }

    public var isClear: Bool {
        text == nil && image == nil
    }

    public static func == (lhs: EmbeddedSubtitlePart, rhs: EmbeddedSubtitlePart) -> Bool {
        lhs.start == rhs.start
            && lhs.end == rhs.end
            && lhs.text == rhs.text
            && lhs.origin == rhs.origin
            && lhs.referenceSize == rhs.referenceSize
            && lhs.image === rhs.image
    }
}

/// A bitmap (PGS, VobSub, DVB) subtitle frame ready for rendering.
public struct EmbeddedSubtitleImage: Equatable {
    public var image: UIImage
    public var origin: CGPoint
    public var referenceSize: CGSize

    public init(image: UIImage, origin: CGPoint, referenceSize: CGSize) {
        self.image = image
        self.origin = origin
        self.referenceSize = referenceSize
    }

    public static func == (lhs: EmbeddedSubtitleImage, rhs: EmbeddedSubtitleImage) -> Bool {
        lhs.image === rhs.image
            && lhs.origin == rhs.origin
            && lhs.referenceSize == rhs.referenceSize
    }
}

/// The currently visible embedded subtitle content. Compared before publishing
/// so the player UI only re-renders when the visible subtitle really changes.
public struct EmbeddedSubtitleDisplay: Equatable {
    public var text: String
    public var images: [EmbeddedSubtitleImage]

    public init(text: String = "", images: [EmbeddedSubtitleImage] = []) {
        self.text = text
        self.images = images
    }

    public static let empty = EmbeddedSubtitleDisplay()

    public var isEmpty: Bool {
        text.isEmpty && images.isEmpty
    }
}

/// Keeps track of subtitle parts consumed from KSPlayer's destructive
/// `search(for:)` queue. Once a part has been returned it stays visible until
/// its own `end` time, a clear part arrives, or a newer part replaces an
/// open-ended part.
public final class EmbeddedSubtitleFeed {
    private struct Entry {
        var part: EmbeddedSubtitlePart
        var sequence: Int
    }

    private var entries: [Entry] = []
    private var nextSequence = 0
    private var lastQueryTime: TimeInterval?
    private let retentionWindow: TimeInterval

    public init(retentionWindow: TimeInterval = 60) {
        self.retentionWindow = max(0, retentionWindow)
    }

    public var cacheCount: Int { entries.count }

    public func reset() {
        entries.removeAll()
        nextSequence = 0
        lastQueryTime = nil
    }

    /// Adds newly decoded parts. Parts with an `.infinity` end are replaced by
    /// any later part, and an empty part clears everything at or before it.
    public func ingest(_ incoming: [EmbeddedSubtitlePart], at time: TimeInterval? = nil) {
        for part in incoming {
            if part.isClear {
                let cut = part.start + 1e-6
                entries.removeAll { $0.part.start <= cut }
                continue
            }
            entries.removeAll { existing in
                existing.part.start < part.start - 1e-6 && existing.part.end.isInfinite
            }
            if entries.contains(where: { sameContent($0.part, part) }) {
                continue
            }
            nextSequence += 1
            entries.append(Entry(part: part, sequence: nextSequence))
        }
        if let time {
            prune(relativeTo: time)
        }
    }

    /// Parts active at `time`, ordered by their original start time.
    public func visibleParts(at time: TimeInterval) -> [EmbeddedSubtitlePart] {
        guard time.isFinite else { return [] }
        let active = entries.filter { entry in
            let part = entry.part
            guard !part.isClear else { return false }
            guard time + 1e-6 >= part.start else { return false }
            if part.end.isInfinite { return true }
            if part.end > part.start {
                return time < part.end - 1e-6
            }
            return abs(time - part.start) <= 1e-6
        }
        return active
            .sorted { lhs, rhs in
                if lhs.part.start != rhs.part.start { return lhs.part.start < rhs.part.start }
                return lhs.sequence < rhs.sequence
            }
            .map(\.part)
    }

    public func display(for parts: [EmbeddedSubtitlePart]) -> EmbeddedSubtitleDisplay {
        let text = parts
            .compactMap(\.text)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let images = parts.compactMap { part -> EmbeddedSubtitleImage? in
            guard let image = part.image else { return nil }
            return EmbeddedSubtitleImage(
                image: image,
                origin: part.origin,
                referenceSize: part.referenceSize
            )
        }
        return EmbeddedSubtitleDisplay(text: text, images: images)
    }

    /// Queries the track at the delay-adjusted playback time, ingests the
    /// consumed parts, and returns what should be visible now. Set
    /// `detectBackwardSeek` to false when the caller resets the feed itself
    /// (for example on a real seek) so a subtitle-delay change is not treated
    /// as a seek.
    @discardableResult
    public func update(
        search: (TimeInterval) -> [EmbeddedSubtitlePart],
        at time: TimeInterval,
        delay: Double = 0,
        detectBackwardSeek: Bool = true
    ) -> EmbeddedSubtitleDisplay {
        let effective = time - SubtitleStyle.clampedDelay(delay)
        if detectBackwardSeek, let last = lastQueryTime, effective + 0.5 < last {
            reset()
        }
        lastQueryTime = effective
        let found = search(effective)
        if !found.isEmpty {
            ingest(found, at: effective)
        } else {
            prune(relativeTo: effective)
        }
        return display(for: visibleParts(at: effective))
    }

    private func sameContent(_ lhs: EmbeddedSubtitlePart, _ rhs: EmbeddedSubtitlePart) -> Bool {
        lhs.start == rhs.start
            && lhs.end == rhs.end
            && lhs.text == rhs.text
            && lhs.origin == rhs.origin
            && lhs.referenceSize == rhs.referenceSize
            && lhs.image === rhs.image
    }

    private func prune(relativeTo time: TimeInterval) {
        guard retentionWindow > 0 else { return }
        let cutoff = time - retentionWindow
        entries.removeAll { entry in
            entry.part.end.isFinite && entry.part.end < cutoff
        }
        if entries.count > 400 {
            entries.removeFirst(entries.count - 400)
        }
    }
}
