import XCTest
@testable import Vesper

final class SubtitleTrackMatcherTests: XCTestCase {
    private func track(
        _ id: String,
        language: String? = nil,
        name: String = "",
        embedded: Bool = true,
        image: Bool = false,
        forced: Bool = false,
        hearingImpaired: Bool = false,
        url: URL? = nil
    ) -> PlayerTrack {
        PlayerTrack(
            id: id,
            name: name,
            language: language,
            isEmbedded: embedded,
            externalURL: url,
            isImage: image,
            isForced: forced,
            isHearingImpaired: hearingImpaired
        )
    }

    // MARK: - Language canonicalisation

    func testCanonicalLanguageMatchesCodesNamesAndRegionalVariants() {
        let expectations: [(String, String?)] = [
            ("en", "en"), ("eng", "en"), ("English", "en"), ("en-US", "en"),
            ("hi", "hi"), ("hin", "hi"), ("Hindi", "hi"),
            ("fr", "fr"), ("fre", "fr"), ("fra", "fr"), ("French", "fr"),
            ("de", "de"), ("ger", "de"), ("deu", "de"), ("German", "de"),
            ("zh", "zh"), ("chi", "zh"), ("zho", "zh"), ("Chinese", "zh"),
            ("zh-Hans", "zh"), ("cmn", "zh"), ("Mandarin", "zh"),
            ("pt-BR", "pt"), ("por", "pt"), ("Portuguese", "pt"),
            ("es", "es"), ("spa", "es"), ("Spanish", "es"),
            ("ja", "ja"), ("jpn", "ja"), ("Japanese", "ja"),
            ("nb", "no"), ("nor", "no"), ("Norwegian", "no"),
            ("English Full", "en"), ("English (US)", "en"),
            ("Français", "fr"), ("Deutsch", "de"), ("Español", "es"),
            ("English SDH", "en"), ("ENG", "en"), ("und", nil),
        ]
        for (raw, expected) in expectations {
            XCTAssertEqual(
                SubtitleTrackMatcher.canonicalLanguage(raw),
                expected,
                "canonicalLanguage(\(raw))"
            )
        }
        XCTAssertNil(SubtitleTrackMatcher.canonicalLanguage(nil))
        XCTAssertNil(SubtitleTrackMatcher.canonicalLanguage(""))
        XCTAssertNil(SubtitleTrackMatcher.canonicalLanguage("hearing impaired"))
    }

    func testTrackNameIsUsedWhenLanguageIsMissingOrUnknown() {
        let englishByName = track("t1", language: nil, name: "English Full")
        let englishUnknownLanguage = track("t2", language: "und", name: "English")
        let englishCode = track("t3", language: "eng", name: "Subtitle 1")
        XCTAssertTrue(SubtitleTrackMatcher.matches(track: englishByName, language: "en"))
        XCTAssertTrue(SubtitleTrackMatcher.matches(track: englishUnknownLanguage, language: "eng"))
        XCTAssertTrue(SubtitleTrackMatcher.matches(track: englishCode, language: "English"))

        let spanish = track("t4", language: "spa", name: "English") // explicit language wins
        XCTAssertTrue(SubtitleTrackMatcher.matches(track: spanish, language: "es"))
        XCTAssertFalse(SubtitleTrackMatcher.matches(track: spanish, language: "en"))
    }

    // MARK: - Forced / hearing impaired

    func testForcedAndHearingImpairedFlagsUseWholeWords() {
        XCTAssertTrue(SubtitleTrackMatcher.isForced(name: "English Forced"))
        XCTAssertTrue(SubtitleTrackMatcher.isForced(name: "Forced"))
        XCTAssertFalse(SubtitleTrackMatcher.isForced(name: "Unforced English"))

        XCTAssertTrue(SubtitleTrackMatcher.isHearingImpaired(name: "English (hearing impaired)"))
        XCTAssertTrue(SubtitleTrackMatcher.isHearingImpaired(name: "English SDH"))
        XCTAssertTrue(SubtitleTrackMatcher.isHearingImpaired(name: "English CC"))
        // "hi" as a token is the Hindi language code, not hearing impaired.
        XCTAssertFalse(SubtitleTrackMatcher.isHearingImpaired(name: "hi"))
        XCTAssertFalse(SubtitleTrackMatcher.isHearingImpaired(name: "English HI"))
        XCTAssertEqual(SubtitleTrackMatcher.canonicalLanguage("hi"), "hi")
        XCTAssertEqual(SubtitleTrackMatcher.canonicalLanguage("hi-IN"), "hi")
    }

    // MARK: - Default choice

    func testPreferenceOffReturnsNoTrack() {
        let tracks = [track("en", language: "eng", name: "English")]
        XCTAssertNil(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks,
                preference: "off",
                deviceLanguages: ["en-US"]
            )
        )
        XCTAssertTrue(SubtitleTrackMatcher.isOff("off"))
        XCTAssertTrue(SubtitleTrackMatcher.isOff(" OFF "))
        XCTAssertEqual(
            SubtitleTrackMatcher.targetLanguages(preference: "off", deviceLanguages: ["en-US"]),
            []
        )
    }

    func testSystemDefaultUsesDeviceLanguageOrder() {
        let tracks = [
            track("fr", language: "fre", name: "French"),
            track("en", language: "eng", name: "English"),
        ]
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks,
                preference: nil,
                deviceLanguages: ["fr-CA", "en-US"]
            )?.id,
            "fr"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks,
                preference: "",
                deviceLanguages: ["ja-JP", "en-GB"]
            )?.id,
            "en"
        )
        XCTAssertNil(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks,
                preference: nil,
                deviceLanguages: ["ja-JP"]
            )
        )
    }

    func testPreferredOrderIsEmbeddedTextThenImageThenExternal() {
        let external = track(
            "external", language: "eng", name: "English External",
            embedded: false, url: URL(string: "https://subs.example.com/en.srt")
        )
        let image = track("image", language: "eng", name: "English Image", image: true)
        let text = track("text", language: "eng", name: "English Full")

        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: [external, image, text],
                preference: "en",
                deviceLanguages: []
            )?.id,
            "text"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: [external, image],
                preference: "en",
                deviceLanguages: []
            )?.id,
            "image"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: [external],
                preference: "en",
                deviceLanguages: []
            )?.id,
            "external"
        )
    }

    func testFullTracksPreferredOverForcedAndHearingImpaired() {
        let forced = track("forced", language: "eng", name: "English Forced", forced: true)
        let hi = track(
            "hi", language: "eng", name: "English (hearing impaired)",
            hearingImpaired: true
        )
        let full = track("full", language: "eng", name: "English Full")

        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: [forced, hi, full],
                preference: "en",
                deviceLanguages: []
            )?.id,
            "full"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: [forced, hi],
                preference: "en",
                deviceLanguages: []
            )?.id,
            "hi"
        )
        // A full track beats a forced track even when the full track is a
        // later category (image/external).
        let fullImage = track("image", language: "eng", name: "English Image", image: true)
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: [forced, fullImage],
                preference: "en",
                deviceLanguages: []
            )?.id,
            "image"
        )
    }

    func testPreferenceMatchesLanguageCodesAndNames() {
        let tracks = [
            track("eng", language: "eng", name: "Subtitle 1"),
            track("hin", language: "hin", name: "Subtitle 2"),
            track("fra", language: "fra", name: "Subtitle 3"),
        ]
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks, preference: "English", deviceLanguages: []
            )?.id,
            "eng"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks, preference: "hi", deviceLanguages: []
            )?.id,
            "hin"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks, preference: "fre", deviceLanguages: []
            )?.id,
            "fra"
        )
        XCTAssertEqual(
            SubtitleTrackMatcher.preferredTrack(
                from: tracks, preference: "de", deviceLanguages: []
            ),
            nil
        )
    }

    func testPlayerTrackCodableDefaultsForOlderPayloads() throws {
        let oldJSON = Data(#"""
        {
          "id": "embedded:subtitle:2",
          "name": "English Full",
          "language": "eng",
          "isEmbedded": true
        }
        """#.utf8)
        let decoded = try JSONDecoder().decode(PlayerTrack.self, from: oldJSON)
        XCTAssertEqual(decoded.id, "embedded:subtitle:2")
        XCTAssertEqual(decoded.name, "English Full")
        XCTAssertEqual(decoded.language, "eng")
        XCTAssertTrue(decoded.isEmbedded)
        XCTAssertNil(decoded.externalURL)
        XCTAssertFalse(decoded.isImage)
        XCTAssertFalse(decoded.isForced)
        XCTAssertFalse(decoded.isHearingImpaired)

        let flagged = track(
            "x", language: "eng", name: "English Forced",
            image: true, forced: true, hearingImpaired: true,
            url: URL(string: "https://example.com/a.srt")
        )
        let roundTripped = try JSONDecoder().decode(
            PlayerTrack.self,
            from: JSONEncoder().encode(flagged)
        )
        XCTAssertEqual(roundTripped, flagged)
    }
}
