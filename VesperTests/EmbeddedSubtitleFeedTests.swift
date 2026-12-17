import XCTest
import UIKit
@testable import Vesper

final class EmbeddedSubtitleFeedTests: XCTestCase {
    /// Mimics KSPlayer's destructive `search(for:)` queue.
    private final class StubQueue {
        var parts: [EmbeddedSubtitlePart]

        init(_ parts: [EmbeddedSubtitlePart]) {
            self.parts = parts
        }

        func search(_ time: TimeInterval) -> [EmbeddedSubtitlePart] {
            let found = parts.filter { part in
                guard !part.isClear else {
                    return abs(part.start - time) <= 1e-9
                }
                return part.start <= time + 1e-9
                    && (part.end.isInfinite || time <= part.end)
            }
            parts.removeAll { part in found.contains(part) }
            return found
        }
    }

    private func textPart(
        _ start: TimeInterval,
        _ end: TimeInterval,
        _ text: String?
    ) -> EmbeddedSubtitlePart {
        EmbeddedSubtitlePart(start: start, end: end, rawText: text)
    }

    func testConsumedPartStaysVisibleUntilItsEnd() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(1, 5, "Hello")])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Hello")
        XCTAssertTrue(queue.parts.isEmpty)
        // KSPlayer's search now returns nothing, but the consumed part is
        // still active and must stay on screen.
        XCTAssertEqual(feed.update(search: queue.search, at: 2.5).text, "Hello")
        XCTAssertEqual(feed.update(search: queue.search, at: 4.9).text, "Hello")
        XCTAssertEqual(feed.update(search: queue.search, at: 5.0).text, "")
        // The expired part is retained briefly so a small seek back works,
        // and pruned once it leaves the retention window.
        XCTAssertEqual(feed.cacheCount, 1)
        XCTAssertEqual(feed.update(search: queue.search, at: 70.0).text, "")
        XCTAssertEqual(feed.cacheCount, 0)
    }

    func testOverlappingPartsJoinTextAndEndIndependently() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([
            textPart(1, 5, "Top"),
            textPart(2, 4, "Bottom"),
        ])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Top")
        XCTAssertEqual(feed.update(search: queue.search, at: 2.0).text, "Top\nBottom")
        XCTAssertEqual(feed.update(search: queue.search, at: 4.5).text, "Top")
        XCTAssertEqual(feed.update(search: queue.search, at: 5.0).text, "")
    }

    func testInfiniteEndLastsUntilClearOrNextPart() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(1, .infinity, "Until next")])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Until next")
        XCTAssertEqual(feed.update(search: queue.search, at: 100.0).text, "Until next")

        queue.parts = [textPart(101, 101, nil)]
        XCTAssertEqual(feed.update(search: queue.search, at: 101.0).text, "")
        XCTAssertEqual(feed.cacheCount, 0)

        queue.parts = [textPart(102, .infinity, "Next")]
        XCTAssertEqual(feed.update(search: queue.search, at: 102.0).text, "Next")
    }

    func testNewerPartReplacesOpenEndedPart() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(1, .infinity, "Old")])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Old")
        queue.parts = [textPart(3, 4, "New")]
        XCTAssertEqual(feed.update(search: queue.search, at: 3.0).text, "New")
        XCTAssertEqual(feed.update(search: queue.search, at: 4.5).text, "")
    }

    func testClearPartRemovesActiveParts() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(1, 10, "Visible")])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Visible")
        queue.parts = [textPart(3, 3, nil)]
        XCTAssertEqual(feed.update(search: queue.search, at: 3.0).text, "")
        XCTAssertEqual(feed.cacheCount, 0)
        XCTAssertEqual(feed.update(search: queue.search, at: 4.0).text, "")
    }

    func testSeekBackResetsConsumedParts() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(0, 5, "Before seek")])

        XCTAssertEqual(feed.update(search: queue.search, at: 4.0).text, "Before seek")
        XCTAssertTrue(queue.parts.isEmpty)
        // Jumping backwards resets the feed, so the consumed part is gone.
        XCTAssertEqual(feed.update(search: queue.search, at: 0.5).text, "")
        XCTAssertEqual(feed.cacheCount, 0)

        queue.parts = [textPart(0.5, 2, "After seek")]
        XCTAssertEqual(feed.update(search: queue.search, at: 0.6).text, "After seek")
    }

    func testResetClearsDisplayForOff() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(1, 10, "Visible")])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Visible")
        feed.reset()
        XCTAssertEqual(feed.cacheCount, 0)
        XCTAssertTrue(feed.display(for: feed.visibleParts(at: 2.0)).isEmpty)
    }

    func testDelayShiftsQueryAndVisibility() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(10, 12, "Delayed")])

        XCTAssertEqual(feed.update(search: queue.search, at: 9.0, delay: 1.0).text, "")
        XCTAssertEqual(feed.update(search: queue.search, at: 11.0, delay: 1.0).text, "Delayed")
        XCTAssertEqual(feed.update(search: queue.search, at: 12.9, delay: 1.0).text, "Delayed")
        XCTAssertEqual(feed.update(search: queue.search, at: 13.1, delay: 1.0).text, "")
    }

    func testDelayChangeDoesNotWipeConsumedPartsWhenSeekDetectionIsOff() {
        let feed = EmbeddedSubtitleFeed()
        let queue = StubQueue([textPart(1, 10, "Visible")])

        XCTAssertEqual(
            feed.update(search: queue.search, at: 5.0, detectBackwardSeek: false).text,
            "Visible"
        )
        // A delay adjustment looks like a backwards query time; the feed
        // must keep its consumed part while the viewer pauses to tweak it.
        XCTAssertEqual(
            feed.update(search: queue.search, at: 5.0, delay: 4.0, detectBackwardSeek: false).text,
            "Visible"
        )
        XCTAssertEqual(
            feed.update(search: queue.search, at: 6.0, delay: 0, detectBackwardSeek: false).text,
            "Visible"
        )
    }

    func testImagePartsBecomeDisplayImages() {
        let feed = EmbeddedSubtitleFeed()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        }
        let part = EmbeddedSubtitlePart(
            start: 1,
            end: 3,
            image: image,
            origin: CGPoint(x: 100, y: 200),
            referenceSize: CGSize(width: 1280, height: 720)
        )
        XCTAssertFalse(part.isClear)
        let queue = StubQueue([part])

        let display = feed.update(search: queue.search, at: 1.5)
        XCTAssertTrue(display.text.isEmpty)
        XCTAssertEqual(display.images.count, 1)
        XCTAssertTrue(display.images[0].image === image)
        XCTAssertEqual(display.images[0].origin, CGPoint(x: 100, y: 200))
        XCTAssertEqual(display.images[0].referenceSize, CGSize(width: 1280, height: 720))
        XCTAssertTrue(feed.update(search: queue.search, at: 4.0).isEmpty)
    }

    func testEmbeddedPartStripsASSTagsAndKeepsLineBreaks() {
        let part = EmbeddedSubtitlePart(
            start: 1,
            end: 2,
            rawText: "{\\an8}{\\i1}First{\\i0}\\NSecond {\\b1}line{\\b0}"
        )
        XCTAssertEqual(part.text, "First\nSecond line")
        XCTAssertFalse(part.isClear)
    }

    func testRetentionPrunesExpiredParts() {
        let feed = EmbeddedSubtitleFeed(retentionWindow: 5)
        let queue = StubQueue([textPart(1, 2, "Short")])

        XCTAssertEqual(feed.update(search: queue.search, at: 1.0).text, "Short")
        XCTAssertEqual(feed.update(search: queue.search, at: 20.0).text, "")
        XCTAssertEqual(feed.cacheCount, 0)
    }
}
