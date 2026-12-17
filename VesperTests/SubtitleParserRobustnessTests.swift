import XCTest
@testable import Vesper

final class SubtitleParserRobustnessTests: XCTestCase {
    private let simpleSRT = """
    1
    00:00:01,000 --> 00:00:04,000
    Hello café

    2
    00:00:05,000 --> 00:00:08,000
    Second line
    """

    // MARK: - Encodings

    func testUTF8BOM() {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data(simpleSRT.utf8)
        let cues = SubtitleParser.parse(data: data)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].text, "Hello café")
    }

    func testUTF16WithAndWithoutBOM() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nCafé\n"
        let leWithBOM = Data([0xFF, 0xFE]) + srt.data(using: .utf16LittleEndian)!
        let beWithBOM = Data([0xFE, 0xFF]) + srt.data(using: .utf16BigEndian)!
        let leNoBOM = srt.data(using: .utf16LittleEndian)!
        let beNoBOM = srt.data(using: .utf16BigEndian)!
        for data in [leWithBOM, beWithBOM, leNoBOM, beNoBOM] {
            let cues = SubtitleParser.parse(data: data)
            XCTAssertEqual(cues.count, 1)
            XCTAssertEqual(cues.first?.text, "Café")
        }
    }

    func testWindows1252LegacyEncoding() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n\u{201C}Quoted\u{201D} café \u{2014} \u{20AC}5\n"
        let data = srt.data(using: .windowsCP1252)!
        let cues = SubtitleParser.parse(data: data)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.first?.text, "\u{201C}Quoted\u{201D} café \u{2014} \u{20AC}5")
    }

    func testWindows1251LegacyEncoding() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nПривет мир\n"
        let data = srt.data(using: .windowsCP1251)!
        let cues = SubtitleParser.parse(data: data)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.first?.text, "Привет мир")
    }

    // MARK: - Formats

    func testDotAndCommaTimestampsMissingCueNumbersAndCRLF() {
        let srt = "00:00:01.000 --> 00:00:02,500\r\nFirst\r\n\r\n" +
            "00:00:03,000 --> 00:00:04.250\r\nSecond\r\n"
        let cues = SubtitleParser.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].startTime, 1.0, accuracy: 0.0001)
        XCTAssertEqual(cues[0].endTime, 2.5, accuracy: 0.0001)
        XCTAssertEqual(cues[0].text, "First")
        XCTAssertEqual(cues[1].startTime, 3.0, accuracy: 0.0001)
        XCTAssertEqual(cues[1].endTime, 4.25, accuracy: 0.0001)
        XCTAssertEqual(cues[1].text, "Second")
    }

    func testWebVTTShortTimestampsCueIdentifiersSettingsAndNotes() {
        let vtt = """
        WEBVTT - test

        NOTE this comment has
        two lines

        STYLE
        ::cue { color: white }

        cue-one
        00:01.000 --> 00:03.500 align:middle line:90%
        <v Speaker>Short time</v>

        00:00:04.000 --> 00:00:06.250
        Two
        lines
        """
        let cues = SubtitleParser.parse(vtt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].startTime, 1.0, accuracy: 0.0001)
        XCTAssertEqual(cues[0].endTime, 3.5, accuracy: 0.0001)
        XCTAssertEqual(cues[0].text, "Short time")
        XCTAssertEqual(cues[1].startTime, 4.0, accuracy: 0.0001)
        XCTAssertEqual(cues[1].endTime, 6.25, accuracy: 0.0001)
        XCTAssertEqual(cues[1].text, "Two\nlines")
    }

    func testGzipBodyIsInflatedAndSizeLimitIsEnforced() {
        // gzip of "1\n00:00:01,000 --> 00:00:04,000\nGZIP LINE\n"
        let base64 = "H4sIABkQI2sC/zPkMjCwAiFDHQMDAwVdXTsFqIAJSIDLPcozQMHH08+VCwAzaaEhKgAAAA=="
        let data = Data(base64Encoded: base64)!
        let cues = SubtitleParser.parse(data: data)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues.first?.text, "GZIP LINE")
        XCTAssertEqual(cues.first?.startTime ?? 0, 1.0, accuracy: 0.0001)

        // A tiny decompression limit rejects the same body.
        XCTAssertTrue(SubtitleParser.parse(data: data, decompressionLimit: 10).isEmpty)
        // Corrupt gzip data is ignored instead of throwing.
        let corrupt = Data([0x1F, 0x8B, 0x08, 0x00, 0x00])
        XCTAssertTrue(SubtitleParser.parse(data: corrupt).isEmpty)
    }

    func testASSCleanup() {
        XCTAssertEqual(
            SubtitleParser.stripTags("{\\an8}{\\i1}Hello{\\i0}\\NWorld{\\b1} again{\\b0}"),
            "Hello\nWorld again"
        )
        XCTAssertEqual(
            SubtitleParser.stripTags("Line one\\NLine two\\h"),
            "Line one\nLine two"
        )
    }

    // MARK: - Header rule

    func testStreamHeadersOnlySentToSameHost() {
        let headers = ["X-Stream-Token": "secret", "Referer": "https://cdn.example.com/"]
        let streamURL = URL(string: "https://cdn.example.com/movie.mp4")!

        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://cdn.example.com/subs/en.srt")!,
                streamURL: streamURL,
                streamHeaders: headers
            ),
            headers
        )
        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://CDN.EXAMPLE.COM/subs/en.srt")!,
                streamURL: streamURL,
                streamHeaders: headers
            ),
            headers
        )
        // Port is not part of the host comparison.
        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://cdn.example.com:8443/subs/en.srt")!,
                streamURL: streamURL,
                streamHeaders: headers
            ),
            headers
        )
        // Different host, sibling subdomain, or unknown host get nothing.
        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://subs.example.net/en.srt")!,
                streamURL: streamURL,
                streamHeaders: headers
            ),
            [:]
        )
        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://sub.cdn.example.com/en.srt")!,
                streamURL: streamURL,
                streamHeaders: headers
            ),
            [:]
        )
        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://cdn.example.com/subs/en.srt")!,
                streamURL: nil,
                streamHeaders: headers
            ),
            [:]
        )
        XCTAssertEqual(
            SubtitleHeaderPolicy.headers(
                for: URL(string: "https://cdn.example.com/subs/en.srt")!,
                streamURL: URL(fileURLWithPath: "/tmp/local.mkv"),
                streamHeaders: headers
            ),
            [:]
        )
    }

    func testOldProfilePayloadWithoutSubtitleLanguageStillDecodes() throws {
        let json = Data(#"""
        {
          "streamStartMode": "picker",
          "autoPlayNextEpisode": true,
          "autoSkipIntro": true,
          "autoSkipRecap": true,
          "autoSkipOutro": false,
          "audioLanguage": "en",
          "playbackSpeed": 1.0
        }
        """#.utf8)
        let decoded = try JSONDecoder().decode(PlaybackPreferences.self, from: json)
        XCTAssertNil(decoded.subtitleLanguage)
        XCTAssertEqual(decoded.audioLanguage, "en")

        var prefs = PlaybackPreferences()
        prefs.subtitleLanguage = "off"
        let roundTripped = try JSONDecoder().decode(
            PlaybackPreferences.self,
            from: JSONEncoder().encode(prefs)
        )
        XCTAssertEqual(roundTripped.subtitleLanguage, "off")
    }
}
