import XCTest
@testable import Vesper

@MainActor
final class PlayerSubtitleTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func makeDirectory(_ label: String) throws -> URL {
        let directory = try TorrentTestSupport.makeTemporaryDirectory(label)
        temporaryDirectories.append(directory)
        return directory
    }

    private func track(
        _ id: String,
        language: String? = nil,
        name: String,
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

    private func ranked(
        _ stream: Vesper.Stream
    ) -> RankedStream {
        RankedStream(stream: stream, guardDecision: .allowed, isLocalDownload: false, score: 1_000)
    }

    private func makeController(
        preference: String? = "en",
        deviceLanguages: [String] = ["en-US"],
        headers: [String: String] = [:],
        streamSubtitles: [StreamSubtitle] = [],
        addons: [Addon] = [],
        initialSubtitleChoice: SubtitleChoice? = nil,
        additionalStreams: [Vesper.Stream] = [],
        subtitleSession: URLSession? = nil
    ) async throws -> (PlayerController, MockPlayerEngine, ProfileManager) {
        let storeDirectory = try makeDirectory("store-\(UUID().uuidString)")
        let profileManager = try await TorrentTestSupport.makeProfileManager(baseDirectory: storeDirectory)
        var profile = try XCTUnwrap(profileManager.activeProfile)
        profile.playbackPreferences.subtitleLanguage = preference
        profile.playbackPreferences.autoSkipIntro = false
        profile.playbackPreferences.autoSkipRecap = false
        profile.playbackPreferences.autoSkipOutro = false
        try await profileManager.updateProfile(profile)
        for addon in addons {
            try await profileManager.upsertAddon(addon)
        }
        let cacheDirectory = try makeDirectory("cache-\(UUID().uuidString)")
        let cache = StreamCacheManager(
            engine: FakeTorrentEngine(),
            profileManager: profileManager,
            cacheDirectory: cacheDirectory
        )
        let keepAlive = BackgroundDownloadKeepAlive(driver: SpySilentAudioDriver(), isEnabled: false)
        let stream = Vesper.Stream(
            id: "direct-1",
            title: "1080p Direct",
            source: .direct(url: URL(string: "https://cdn.example.com/movie.mp4")!),
            quality: "1080p",
            headers: headers,
            subtitles: streamSubtitles
        )
        let rankedStream = ranked(stream)
        let available = [rankedStream] + additionalStreams.map(ranked)
        let resolver = SkipSegmentResolver(
            introDB: IntroDBClient(session: MockURLProtocol.makeSession()),
            aniSkip: AniSkipClient(session: MockURLProtocol.makeSession())
        )
        let controller = PlayerController(
            title: Title(
                tmdbID: 550,
                externalIDs: ExternalIDs(imdbID: "tt0111161"),
                name: "Test Title",
                kind: .movie,
                runtimeMinutes: 120
            ),
            initialStream: rankedStream,
            availableStreams: available,
            profileManager: profileManager,
            streamCacheManager: cache,
            backgroundKeepAlive: keepAlive,
            skipSegmentResolver: resolver,
            stremioClient: StremioAddonClient(session: MockURLProtocol.makeSession()),
            subtitleSession: subtitleSession ?? MockURLProtocol.makeSession(),
            torrentPollInterval: 0.01,
            deviceLanguages: deviceLanguages,
            initialSubtitleChoice: initialSubtitleChoice
        )
        let mock = MockPlayerEngine()
        controller.attachEngine(mock)
        return (controller, mock, profileManager)
    }

    private func waitUntil(
        timeout: TimeInterval = 2.5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func srtData(_ text: String, start: String = "00:00:01,000", end: String = "00:00:03,000") -> Data {
        Data("1\n\(start) --> \(end)\n\(text)\n".utf8)
    }

    private let gzipSubtitleBase64 =
        "H4sIABkQI2sC/zPkMjCwAiFDHQMDAwVdXTsFqIAJSIDLPcozQMHH08+VCwAzaaEhKgAAAA=="

    // MARK: - Default selection

    func testDefaultSelectionPrefersFullEmbeddedTextTrack() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, mock, _) = try await makeController(preference: "en")
        await controller.start()
        let englishText = track("text", language: "eng", name: "English Full")
        let englishForced = track("forced", language: "eng", name: "English Forced", forced: true)
        let englishHI = track("hi", language: "eng", name: "English (hearing impaired)", hearingImpaired: true)
        let englishImage = track("image", language: "eng", name: "English Image", image: true)
        let hindi = track("hin", language: "hin", name: "Hindi")

        controller.updateEngineTracks(
            audio: [],
            subtitle: [englishForced, englishHI, englishImage, englishText, hindi]
        )

        XCTAssertEqual(controller.selectedSubtitleTrackID, englishText.id)
        XCTAssertEqual(mock.selectedSubtitleTracks.compactMap { $0?.id }.last, englishText.id)
        XCTAssertTrue(controller.manualSubtitleChoice == nil)
        await controller.close()
    }

    func testDefaultSelectionUsesDeviceLanguageForSystemDefault() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, _, _) = try await makeController(
            preference: nil,
            deviceLanguages: ["hi-IN", "en-US"]
        )
        await controller.start()
        let english = track("en", language: "eng", name: "English")
        let hindi = track("hi", language: "hin", name: "Hindi")
        controller.updateEngineTracks(audio: [], subtitle: [english, hindi])
        XCTAssertEqual(controller.selectedSubtitleTrackID, hindi.id)
        await controller.close()
    }

    func testDefaultSelectionFallsBackToNextDeviceLanguage() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, _, _) = try await makeController(
            preference: nil,
            deviceLanguages: ["ja-JP", "en-US"]
        )
        await controller.start()
        let english = track("en", language: "eng", name: "English")
        let hindi = track("hi", language: "hin", name: "Hindi")
        controller.updateEngineTracks(audio: [], subtitle: [hindi, english])
        XCTAssertEqual(controller.selectedSubtitleTrackID, english.id)
        await controller.close()
    }

    func testDefaultSelectionPicksNothingWhenNoTrackMatches() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, mock, _) = try await makeController(preference: "ja")
        await controller.start()
        controller.updateEngineTracks(
            audio: [],
            subtitle: [
                track("en", language: "eng", name: "English"),
                track("hi", language: "hin", name: "Hindi"),
            ]
        )
        XCTAssertNil(controller.selectedSubtitleTrackID)
        XCTAssertTrue(mock.selectedSubtitleTracks.isEmpty)
        await controller.close()
    }

    func testPreferenceOffSelectsNothing() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, mock, _) = try await makeController(preference: "off")
        await controller.start()
        controller.updateEngineTracks(
            audio: [],
            subtitle: [track("en", language: "eng", name: "English")]
        )
        XCTAssertNil(controller.selectedSubtitleTrackID)
        XCTAssertTrue(mock.selectedSubtitleTracks.isEmpty)
        await controller.close()
    }

    func testEmbeddedImagePreferredOverExternalAndTextOverImage() async throws {
        let subtitleURL = URL(string: "https://cdn.example.com/subs/en.srt")!
        MockURLProtocol.setHandler { request in
            if request.path == "/subs/en.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/x-subrip"],
                    body: self.srtData("External")
                )
            }
            return .json("{}", status: 404)
        }
        let (controller, _, _) = try await makeController(
            preference: "en",
            streamSubtitles: [StreamSubtitle(url: subtitleURL, language: "eng", label: "English External")]
        )
        await controller.start()
        XCTAssertEqual(controller.externalSubtitleTracks.count, 1)
        let image = track("image", language: "eng", name: "English Image", image: true)
        let text = track("text", language: "eng", name: "English Text")

        // External-only first (embedded tracks not yet enumerated).
        controller.updateEngineTracks(audio: [], subtitle: [])
        let externalApplies = await waitUntil {
            controller.selectedSubtitleTrackID?.hasPrefix("external:") == true
        }
        XCTAssertTrue(externalApplies)
        XCTAssertTrue(controller.subtitleCues.isEmpty || controller.selectedSubtitleTrackID != nil)
        await controller.close()

        // With embedded tracks available, image beats external and text beats image.
        let (controller2, _, _) = try await makeController(
            preference: "en",
            streamSubtitles: [StreamSubtitle(url: subtitleURL, language: "eng", label: "English External")]
        )
        await controller2.start()
        controller2.updateEngineTracks(audio: [], subtitle: [image])
        XCTAssertEqual(controller2.selectedSubtitleTrackID, image.id)
        await controller2.close()

        let (controller3, _, _) = try await makeController(
            preference: "en",
            streamSubtitles: [StreamSubtitle(url: subtitleURL, language: "eng", label: "English External")]
        )
        await controller3.start()
        controller3.updateEngineTracks(audio: [], subtitle: [image, text])
        XCTAssertEqual(controller3.selectedSubtitleTrackID, text.id)
        await controller3.close()
    }

    // MARK: - Late external tracks and manual choices

    func testLateExternalTrackAppliesDefaultOnceItArrives() async throws {
        let subtitleURL = URL(string: "https://cdn.example.com/subs/en.srt")!
        MockURLProtocol.setHandler { request in
            if request.path.hasPrefix("/subtitles/movie/") {
                let body = """
                {"subtitles":[{"id":"en","url":"\(subtitleURL.absoluteString)","lang":"eng","label":"English External"}]}
                """
                return .json(body, delay: 0.25)
            }
            if request.path == "/subs/en.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/x-subrip"],
                    body: self.srtData("External English")
                )
            }
            return .json("{}", status: 404)
        }
        let addon = Addon(
            id: "test.subs",
            name: "Test Subs",
            manifestURL: URL(string: "https://cdn.example.com/manifest.json")!,
            resources: ["subtitles"],
            types: ["movie"]
        )
        let (controller, _, _) = try await makeController(preference: "en", addons: [addon])
        let startTask = Task { await controller.start() }
        let installed = await waitUntil { controller.playbackURL != nil }
        XCTAssertTrue(installed)

        // Playback started with no matching embedded track yet.
        controller.updateEngineTracks(audio: [], subtitle: [track("hin", language: "hin", name: "Hindi")])
        XCTAssertNil(controller.selectedSubtitleTrackID)

        await startTask.value
        let selected = await waitUntil {
            controller.selectedSubtitleTrackID?.hasPrefix("external:") == true
                && controller.subtitleCues.count == 1
        }
        XCTAssertTrue(selected)
        XCTAssertEqual(controller.subtitleCues.first?.text, "External English")
        XCTAssertNil(controller.manualSubtitleChoice)
        await controller.close()
    }

    func testManualOffBlocksLateExternalDefaultAndReEnumeration() async throws {
        let subtitleURL = URL(string: "https://cdn.example.com/subs/en.srt")!
        MockURLProtocol.setHandler { request in
            if request.path.hasPrefix("/subtitles/movie/") {
                let body = """
                {"subtitles":[{"id":"en","url":"\(subtitleURL.absoluteString)","lang":"eng","label":"English External"}]}
                """
                return .json(body, delay: 0.25)
            }
            if request.path == "/subs/en.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/x-subrip"],
                    body: self.srtData("External English")
                )
            }
            return .json("{}", status: 404)
        }
        let addon = Addon(
            id: "test.subs",
            name: "Test Subs",
            manifestURL: URL(string: "https://cdn.example.com/manifest.json")!,
            resources: ["subtitles"],
            types: ["movie"]
        )
        let (controller, mock, _) = try await makeController(preference: "en", addons: [addon])
        let startTask = Task { await controller.start() }
        let installed = await waitUntil { controller.playbackURL != nil }
        XCTAssertTrue(installed)

        await controller.selectSubtitleTrack(nil)
        XCTAssertEqual(controller.manualSubtitleChoice, .off)
        controller.updateEngineTracks(
            audio: [],
            subtitle: [track("en", language: "eng", name: "English")]
        )
        await startTask.value
        try? await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertNil(controller.selectedSubtitleTrackID)
        XCTAssertTrue(controller.subtitleCues.isEmpty)
        XCTAssertEqual(controller.manualSubtitleChoice, .off)
        XCTAssertFalse(MockURLProtocol.requests.contains { $0.path == "/subs/en.srt" })
        XCTAssertTrue(mock.selectedSubtitleTracks.compactMap { $0?.id }.isEmpty)
        await controller.close()
    }

    func testReconnectRestoresSelectedTracks() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, mock, _) = try await makeController(preference: "en")
        await controller.start()
        let english = track("en", language: "eng", name: "English")
        let audio = [track("a1", name: "Hindi"), track("a2", name: "English")]
        controller.updateEngineTracks(audio: audio, subtitle: [english])
        controller.selectAudioTrack(audio[1])
        controller.updatePlaybackTime(240, duration: 7200)
        controller.handleEngineState(isPlaying: true, isBuffering: false)
        let subtitleSelections = mock.selectedSubtitleTracks.count
        let audioSelections = mock.selectedAudioTrackIDs.count

        controller.handlePlaybackError("The network connection was lost.")
        let reloaded = await waitUntil { mock.loadCount == 2 }
        XCTAssertTrue(reloaded)
        controller.updateEngineTracks(audio: audio, subtitle: [english])

        XCTAssertEqual(mock.selectedSubtitleTracks.count, subtitleSelections + 1)
        XCTAssertEqual(mock.selectedSubtitleTracks.last??.id, "en")
        XCTAssertEqual(mock.selectedAudioTrackIDs.count, audioSelections + 1)
        XCTAssertEqual(mock.selectedAudioTrackIDs.last, "a2")
        await controller.close()
    }

    func testFullTrackArrivingLaterReplacesForcedDefault() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, _, _) = try await makeController(preference: "en")
        await controller.start()
        let forced = track("forced", language: "eng", name: "English Forced", forced: true)
        controller.updateEngineTracks(audio: [], subtitle: [forced])
        XCTAssertEqual(controller.selectedSubtitleTrackID, "forced")
        let full = track("full", language: "eng", name: "English")
        controller.updateEngineTracks(audio: [], subtitle: [forced, full])
        XCTAssertEqual(controller.selectedSubtitleTrackID, "full")
        await controller.close()
    }

    func testManualChoiceIsNeverOverwrittenByDefaultOnReenumeration() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, mock, _) = try await makeController(preference: "en")
        await controller.start()
        let english = track("en", language: "eng", name: "English")
        let hindi = track("hi", language: "hin", name: "Hindi")
        controller.updateEngineTracks(audio: [], subtitle: [english, hindi])
        XCTAssertEqual(controller.selectedSubtitleTrackID, english.id)

        await controller.selectSubtitleTrack(hindi)
        XCTAssertEqual(controller.selectedSubtitleTrackID, hindi.id)
        XCTAssertEqual(controller.manualSubtitleChoice, .language("hi"))

        // Tracks enumerated again (with more languages) must not reset the
        // viewer's manual choice to the default English track.
        controller.updateEngineTracks(
            audio: [],
            subtitle: [
                track("fr", language: "fra", name: "French"),
                english,
                hindi,
            ]
        )
        XCTAssertEqual(controller.selectedSubtitleTrackID, hindi.id)
        XCTAssertEqual(mock.selectedSubtitleTracks.compactMap { $0?.id }.last, hindi.id)
        await controller.close()
    }

    func testManualLanguageAndOffCarryAcrossStreamSwitch() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let second = Vesper.Stream(
            id: "direct-2",
            title: "720p Mirror",
            source: .direct(url: URL(string: "https://cdn.example.com/movie2.mp4")!),
            quality: "720p"
        )
        let (controller, mock, _) = try await makeController(
            preference: "en",
            additionalStreams: [second]
        )
        await controller.start()
        let english = track("s1-en", language: "eng", name: "English")
        let hindi = track("s1-hi", language: "hin", name: "Hindi")
        controller.updateEngineTracks(audio: [], subtitle: [english, hindi])
        XCTAssertEqual(controller.selectedSubtitleTrackID, english.id)
        await controller.selectSubtitleTrack(hindi)

        await controller.switchStream(to: ranked(second))
        let newEnglish = track("s2-en", language: "eng", name: "English")
        let newHindi = track("s2-hi", language: "hin", name: "Hindi")
        controller.updateEngineTracks(audio: [], subtitle: [newEnglish, newHindi])
        XCTAssertEqual(controller.selectedSubtitleTrackID, newHindi.id)
        XCTAssertEqual(controller.manualSubtitleChoice, .language("hi"))
        XCTAssertEqual(mock.selectedSubtitleTracks.compactMap { $0?.id }.last, newHindi.id)

        // Turning subtitles Off by hand also survives the next switch.
        await controller.selectSubtitleTrack(nil)
        await controller.switchStream(to: ranked(second))
        let thirdEnglish = track("s3-en", language: "eng", name: "English")
        controller.updateEngineTracks(audio: [], subtitle: [thirdEnglish])
        XCTAssertNil(controller.selectedSubtitleTrackID)
        XCTAssertEqual(controller.manualSubtitleChoice, .off)
        await controller.close()
    }

    func testSwitchStreamReappliesDefaultWhenNoManualChoice() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let second = Vesper.Stream(
            id: "direct-2",
            title: "720p Mirror",
            source: .direct(url: URL(string: "https://cdn.example.com/movie2.mp4")!),
            quality: "720p"
        )
        let (controller, _, _) = try await makeController(
            preference: "en",
            additionalStreams: [second]
        )
        await controller.start()
        controller.updateEngineTracks(
            audio: [],
            subtitle: [track("s1-en", language: "eng", name: "English")]
        )
        XCTAssertEqual(controller.selectedSubtitleTrackID, "s1-en")

        await controller.switchStream(to: ranked(second))
        XCTAssertNil(controller.selectedSubtitleTrackID)
        controller.updateEngineTracks(
            audio: [],
            subtitle: [
                track("s2-fr", language: "fra", name: "French"),
                track("s2-en", language: "eng", name: "English"),
            ]
        )
        XCTAssertEqual(controller.selectedSubtitleTrackID, "s2-en")
        await controller.close()
    }

    func testInheritedSubtitleChoiceAppliesToNewEpisodeController() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let english = track("en", language: "eng", name: "English")
        let hindi = track("hi", language: "hin", name: "Hindi")

        let (languageController, _, _) = try await makeController(
            preference: "en",
            initialSubtitleChoice: .language("hi")
        )
        await languageController.start()
        languageController.updateEngineTracks(audio: [], subtitle: [english, hindi])
        XCTAssertEqual(languageController.selectedSubtitleTrackID, hindi.id)
        await languageController.close()

        let (offController, _, _) = try await makeController(
            preference: "en",
            initialSubtitleChoice: .off
        )
        await offController.start()
        offController.updateEngineTracks(audio: [], subtitle: [english, hindi])
        XCTAssertNil(offController.selectedSubtitleTrackID)
        await offController.close()
    }

    // MARK: - Off, publishing and delay

    func testOffClearsEmbeddedAndExternalSubtitles() async throws {
        let subtitleURL = URL(string: "https://cdn.example.com/subs/en.srt")!
        MockURLProtocol.setHandler { request in
            if request.path == "/subs/en.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/x-subrip"],
                    body: self.srtData("External cue")
                )
            }
            return .json("{}", status: 404)
        }
        let (controller, mock, _) = try await makeController(preference: "en")
        await controller.start()
        let english = track("en", language: "eng", name: "English")
        controller.updateEngineTracks(audio: [], subtitle: [english])
        controller.updateEmbeddedSubtitle(
            EmbeddedSubtitleDisplay(text: "Embedded"),
            trackID: english.id
        )
        XCTAssertEqual(controller.embeddedSubtitleDisplay.text, "Embedded")

        await controller.selectSubtitleTrack(nil)
        XCTAssertNil(controller.selectedSubtitleTrackID)
        XCTAssertTrue(controller.embeddedSubtitleDisplay.isEmpty)
        XCTAssertEqual(controller.manualSubtitleChoice, .off)
        XCTAssertNil(mock.selectedSubtitleTracks.last ?? nil)
        XCTAssertEqual(controller.activeSubtitleText, "")

        let external = track(
            "external",
            language: "eng",
            name: "English External",
            embedded: false,
            url: subtitleURL
        )
        await controller.selectSubtitleTrack(external)
        controller.updatePlaybackTime(1.5)
        XCTAssertEqual(controller.activeSubtitleText, "External cue")
        await controller.selectSubtitleTrack(nil)
        XCTAssertEqual(controller.activeSubtitleText, "")
        XCTAssertTrue(controller.subtitleCues.isEmpty)
        await controller.close()
    }

    func testEmbeddedDisplayOnlyUpdatesForSelectedTrack() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, _, _) = try await makeController(preference: "en")
        await controller.start()
        let english = track("en", language: "eng", name: "English")
        controller.updateEngineTracks(audio: [], subtitle: [english])
        XCTAssertEqual(controller.selectedSubtitleTrackID, english.id)

        controller.updateEmbeddedSubtitle(
            EmbeddedSubtitleDisplay(text: "Line one"),
            trackID: english.id
        )
        XCTAssertEqual(controller.embeddedSubtitleDisplay.text, "Line one")

        controller.updateEmbeddedSubtitle(
            EmbeddedSubtitleDisplay(text: "Stale track"),
            trackID: "other-track"
        )
        XCTAssertEqual(controller.embeddedSubtitleDisplay.text, "Line one")

        controller.updateEmbeddedSubtitle(
            EmbeddedSubtitleDisplay(text: "Line two"),
            trackID: english.id
        )
        XCTAssertEqual(controller.embeddedSubtitleDisplay.text, "Line two")
        await controller.close()
    }

    func testDelayChangeRefreshesEmbeddedSubtitle() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 404) }
        let (controller, mock, _) = try await makeController(preference: "en")
        await controller.start()
        controller.updateEngineTracks(
            audio: [],
            subtitle: [track("en", language: "eng", name: "English")]
        )
        controller.adjustSubtitleDelay(by: 0.5)
        controller.resetSubtitleDelay()
        XCTAssertEqual(mock.refreshEmbeddedCount, 2)
        await controller.close()
    }

    // MARK: - External subtitle loading

    func testExternalSubtitleRequestsHeadersSameHostOnlyAndReportsErrors() async throws {
        let srt = srtData("External cue")
        let gzip = Data(base64Encoded: gzipSubtitleBase64)!
        MockURLProtocol.setHandler { request in
            if request.path == "/same.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/x-subrip"],
                    body: srt
                )
            }
            if request.path == "/other.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/x-subrip"],
                    body: srt
                )
            }
            if request.path == "/missing.srt" {
                return .json("{}", status: 404)
            }
            if request.path == "/gzip.srt" {
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/gzip"],
                    body: gzip
                )
            }
            return .json("{}", status: 404)
        }
        let (controller, _, _) = try await makeController(
            preference: "off",
            headers: ["X-Stream-Token": "secret"]
        )
        await controller.start()

        let sameHost = track(
            "same",
            language: "eng",
            name: "Same host",
            embedded: false,
            url: URL(string: "https://cdn.example.com/same.srt")!
        )
        await controller.selectSubtitleTrack(sameHost)
        XCTAssertEqual(controller.subtitleCues.count, 1)
        XCTAssertNil(controller.subtitleErrorMessage)
        let sameRequest = MockURLProtocol.requests.last { $0.path == "/same.srt" }
        XCTAssertEqual(sameRequest?.header("X-Stream-Token"), "secret")

        let otherHost = track(
            "other",
            language: "eng",
            name: "Other host",
            embedded: false,
            url: URL(string: "https://subs.example.net/other.srt")!
        )
        await controller.selectSubtitleTrack(otherHost)
        XCTAssertEqual(controller.subtitleCues.count, 1)
        let otherRequest = MockURLProtocol.requests.last { $0.path == "/other.srt" }
        XCTAssertNil(otherRequest?.header("X-Stream-Token"))

        let missing = track(
            "missing",
            language: "eng",
            name: "Missing",
            embedded: false,
            url: URL(string: "https://cdn.example.com/missing.srt")!
        )
        await controller.selectSubtitleTrack(missing)
        XCTAssertTrue(controller.subtitleCues.isEmpty)
        XCTAssertEqual(controller.subtitleErrorMessage, "Subtitles failed with HTTP status 404.")
        controller.updatePlaybackTime(1.5)
        XCTAssertEqual(controller.activeSubtitleText, "")

        let gzipped = track(
            "gz",
            language: "eng",
            name: "Gzip",
            embedded: false,
            url: URL(string: "https://cdn.example.com/gzip.srt")!
        )
        await controller.selectSubtitleTrack(gzipped)
        XCTAssertNil(controller.subtitleErrorMessage)
        XCTAssertEqual(controller.subtitleCues.count, 1)
        controller.updatePlaybackTime(1.5)
        XCTAssertEqual(controller.activeSubtitleText, "GZIP LINE")
        await controller.close()
    }
}
