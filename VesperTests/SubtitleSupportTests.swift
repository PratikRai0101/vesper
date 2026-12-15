import XCTest
@testable import Vesper

final class SubtitleSupportTests: XCTestCase {
    func testSRTParsingStripsHTMLTagsAndSortsCues() {
        let srt = """
        1
        00:00:02,500 --> 00:00:05,000
        <i>Hello</i> <font color="#ff0000">world</font>

        2
        00:00:06,000 --> 00:00:09,250
        Second <b>line</b>
        with &amp; entity
        """

        let cues = SubtitleParser.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].startTime, 2.5, accuracy: 0.0001)
        XCTAssertEqual(cues[0].endTime, 5.0, accuracy: 0.0001)
        XCTAssertEqual(cues[0].text, "Hello world")
        XCTAssertEqual(cues[1].startTime, 6.0, accuracy: 0.0001)
        XCTAssertEqual(cues[1].endTime, 9.25, accuracy: 0.0001)
        XCTAssertEqual(cues[1].text, "Second line\nwith & entity")
    }

    func testWebVTTTracksShortTimestampsCueSettingsAndStripsMarkup() {
        let vtt = """
        WEBVTT

        NOTE this is a comment

        cue-1
        00:01.000 --> 00:03.500 align:middle line:90%
        <v Speaker>Welcome <c.yellow>back</c>

        00:00:04.000 --> 00:00:06.250
        {\\an8}Second cue
        """

        let cues = SubtitleParser.parse(vtt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].startTime, 1.0, accuracy: 0.0001)
        XCTAssertEqual(cues[0].endTime, 3.5, accuracy: 0.0001)
        XCTAssertEqual(cues[0].text, "Welcome back")
        XCTAssertEqual(cues[1].startTime, 4.0, accuracy: 0.0001)
        XCTAssertEqual(cues[1].endTime, 6.25, accuracy: 0.0001)
        XCTAssertEqual(cues[1].text, "Second cue")
    }

    func testTimingOffsetAdjustsActiveCueLookup() {
        let cues = [
            SubtitleCue(startTime: 10.0, endTime: 12.0, text: "First"),
            SubtitleCue(startTime: 12.0, endTime: 14.0, text: "Second"),
        ]

        // Positive delay pushes subtitles later.
        XCTAssertNil(SubtitleParser.activeText(in: cues, at: 9.6, delaySeconds: 0.5))
        XCTAssertNil(SubtitleParser.activeText(in: cues, at: 10.2, delaySeconds: 0.5))
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 10.6, delaySeconds: 0.5), "First")
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 12.2, delaySeconds: 0.5), "First")
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 12.6, delaySeconds: 0.5), "Second")
        XCTAssertNil(SubtitleParser.activeText(in: cues, at: 10.8, delaySeconds: 1.0))

        // Negative delay shows subtitles earlier.
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 9.7, delaySeconds: -0.5), "First")
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 11.6, delaySeconds: -0.5), "Second")

        // Cue boundaries are half-open: the end timestamp is not active,
        // while the next cue's start timestamp is.
        XCTAssertEqual(SubtitleParser.activeText(in: cues, at: 12.0, delaySeconds: 0), "Second")
        XCTAssertNil(SubtitleParser.activeText(in: cues, at: 14.0, delaySeconds: 0))
    }

    func testSubtitleStyleDelayNudgesAndClamps() throws {
        var style = SubtitleStyle()
        XCTAssertEqual(style.fontSize, 24)
        XCTAssertEqual(style.textColorHex, "#FFFFFF")
        XCTAssertEqual(style.backgroundOpacity, 0.55, accuracy: 0.0001)
        XCTAssertEqual(style.bottomMargin, 36)
        XCTAssertFalse(style.isBold)
        XCTAssertEqual(style.delaySeconds, 0)

        style.adjustDelay(by: 0.5)
        XCTAssertEqual(style.delaySeconds, 0.5, accuracy: 0.0001)
        style.adjustDelay(by: -0.5)
        XCTAssertEqual(style.delaySeconds, 0, accuracy: 0.0001)

        style.adjustDelay(by: 100)
        XCTAssertEqual(style.delaySeconds, 15.0, accuracy: 0.0001)
        style.adjustDelay(by: -100)
        XCTAssertEqual(style.delaySeconds, -15.0, accuracy: 0.0001)

        let overClamped = SubtitleStyle(delaySeconds: 42)
        XCTAssertEqual(overClamped.delaySeconds, 15.0)
        XCTAssertEqual(SubtitleStyle(delaySeconds: -42).delaySeconds, -15.0)

        let encoded = try JSONEncoder().encode(SubtitleStyle(fontSize: 30, delaySeconds: 3.5))
        let decoded = try JSONDecoder().decode(SubtitleStyle.self, from: encoded)
        XCTAssertEqual(decoded.delaySeconds, 3.5, accuracy: 0.0001)
        XCTAssertEqual(decoded.fontSize, 30)

        let clampedJSON = Data(#"{"delaySeconds": 99.0, "fontSize": 22}"#.utf8)
        let decodedClamped = try JSONDecoder().decode(SubtitleStyle.self, from: clampedJSON)
        XCTAssertEqual(decodedClamped.delaySeconds, 15.0)
        XCTAssertEqual(decodedClamped.fontSize, 22)
    }

    func testParserAcceptsCRLFAndEmptyInput() {
        let srt = "1\r\n00:00:01,000 --> 00:00:02,000\r\nLine\r\n\r\n"
        let cues = SubtitleParser.parse(srt)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.first?.text, "Line")
        XCTAssertTrue(SubtitleParser.parse("").isEmpty)
        XCTAssertTrue(SubtitleParser.parse("not a subtitle").isEmpty)
    }
}
