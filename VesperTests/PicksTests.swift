import XCTest
@testable import Vesper

final class PicksTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_200_000)

    private func video(
        _ id: String, channel: PickChannel = PickChannels.starters[0], minutes: Int? = 14, outside: Bool = false
    ) -> PickVideo {
        PickVideo(
            id: id, title: "Video \(id)", channelID: channel.id, channelName: channel.name,
            theme: channel.theme, published: now.addingTimeInterval(-90 * 86_400),
            seconds: minutes.map { $0 * 60 }, isOutside: outside
        )
    }

    /// Ten videos for every channel, with lengths from 8 to 71 minutes.
    private func sample() -> (feeds: [String: PickChannelFeed], lengths: [String: Int]) {
        var feeds: [String: PickChannelFeed] = [:]
        var lengths: [String: Int] = [:]
        for channel in PickChannels.starters + PickChannels.outside {
            feeds[channel.id] = PickChannelFeed(entries: (0..<10).map { index in
                let id = "\(channel.id.suffix(6))\(index)"
                lengths[id] = (8 + index * 7) * 60
                return PickFeedEntry(
                    id: id, title: "Story \(index)", published: now.addingTimeInterval(-Double(index) * 40 * 86_400),
                    views: 1_000 * (index + 1), isPopular: index > 4
                )
            }, fetchedAt: now)
        }
        return (feeds, lengths)
    }

    private func edition(_ state: PicksState, day: String = "2026-12-25") -> PicksEdition {
        let (feeds, lengths) = sample()
        let planner = PicksPlanner(state: state, feeds: feeds, day: day, now: now)
        return planner.edition(from: planner.candidates(lengths: lengths))
    }

    // MARK: - Reading YouTube

    func testFeedIsReadWithTitleDateAndViews() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
         <title>Channel</title>
         <entry><id>yt:video:abc</id><yt:videoId>abc</yt:videoId><title>Tom &amp; me</title>
          <published>2026-11-01T00:04:49+00:00</published>
          <media:group><media:title>Tom &amp; me</media:title><media:community>
          <media:statistics views="1234"/></media:community></media:group></entry>
        </feed>
        """
        let entries = PickFeedParser.entries(in: Data(xml.utf8), isPopular: false)
        XCTAssertEqual(entries.map(\.id), ["abc"])
        XCTAssertEqual(entries.first?.title, "Tom & me")
        XCTAssertEqual(entries.first?.views, 1234)
        XCTAssertNotNil(entries.first?.published)
    }

    func testFeedAddressAsksForLongVideosOnly() {
        XCTAssertEqual(
            PicksFeedClient.feedURL(channelID: "UCtinbF-Q-fVthA0qrFQTgXQ", popular: false)?.absoluteString,
            "https://www.youtube.com/feeds/videos.xml?playlist_id=UULFtinbF-Q-fVthA0qrFQTgXQ"
        )
        XCTAssertNil(PicksFeedClient.feedURL(channelID: "../etc", popular: false))
    }

    func testLengthComesFromTheEmbedPage() {
        let page = #"x previewPlayabilityStatus\":{\"status\":\"OK\",\"playableInEmbed\":true} y videoDurationSeconds\":\"547\",\"z"#
        XCTAssertEqual(PicksFeedClient.length(inEmbedPage: page), 547)
        XCTAssertEqual(PicksFeedClient.length(inEmbedPage: page.replacingOccurrences(of: "true", with: "false")), 0)
        XCTAssertEqual(PicksFeedClient.length(inEmbedPage: page.replacingOccurrences(of: "OK", with: "ERROR")), 0)
        XCTAssertNil(PicksFeedClient.length(inEmbedPage: "<html>Sign in to the network</html>"))
    }

    func testChannelIsFoundFromWhatPeoplePaste() {
        func page(_ text: String) -> String? { PicksFeedClient.channelPage(for: text)?.absoluteString }
        XCTAssertEqual(page("@CaseyNeistat"), "https://www.youtube.com/@CaseyNeistat")
        XCTAssertEqual(page(" Casey Neistat "), "https://www.youtube.com/@CaseyNeistat")
        XCTAssertEqual(page("https://m.youtube.com/@casey/videos?si=track"), "https://www.youtube.com/@casey/videos")
        XCTAssertEqual(page("https://youtu.be/gB156bGX_5Y?si=track"), "https://youtu.be/gB156bGX_5Y")
        XCTAssertEqual(page("youtube.com/watch?v=gB156bGX_5Y&t=10"), "https://www.youtube.com/watch?v=gB156bGX_5Y")
        XCTAssertNil(page("https://example.com/@casey"))
        XCTAssertNil(page("  "))
    }

    func testChannelNameAndIdComeFromTheRightPlaceOnThePage() {
        let channel = #"<meta property="og:title" content="Matt D&#39;Avella"> "externalId":"UCJ24N4O0bP7LGLBDvye7oCA""#
        XCTAssertEqual(PicksFeedClient.channel(inPage: channel)?.name, "Matt D’Avella")
        let watch = #"<meta property="og:title" content="A video"> "externalChannelId":"UCJ24N4O0bP7LGLBDvye7oCA","ownerChannelName":"Matt""#
        XCTAssertEqual(PicksFeedClient.channel(inPage: watch)?.name, "Matt")
        XCTAssertNil(PicksFeedClient.channel(inPage: "<html></html>"))
    }

    func testTitlesLoseEmojiAndTheChannelsOwnName() {
        XCTAssertEqual(
            PickFeedParser.tidyTitle("Paris by night | DW Documentary", channelName: "DW Documentary"), "Paris by night"
        )
        XCTAssertEqual(PickFeedParser.tidyTitle("How are Microchips Made? 🖥️🛠️ Steps", channelName: "X"),
                       "How are Microchips Made? Steps")
        XCTAssertEqual(PickFeedParser.tidyTitle("Edgar Wright - Visual Comedy", channelName: "Every Frame"),
                       "Edgar Wright - Visual Comedy")
    }

    // MARK: - What is left out

    func testLeftOutTitles() {
        for title in [
            "Minecraft gameplay part 3", "Python full course for beginners", "NEW Claude Update is Absolutely INSANE!",
            "🔴 24/7 lofi radio", "Editing YOUR Photos!!", "Out of a Flood - Official Trailer | A Film",
            "THIS IS THE MOST EXPENSIVE PLANE TICKET IN THE WORLD"
        ] {
            XCTAssertFalse(PicksFilter.allows(title: title), title)
        }
        for title in [
            "DO HARD THINGS", "my solo trip to the swiss alps", "The Vanishing of Flight 370",
            "The Psychology of Premium Apps", "Saying NO to Mr. Beast", "Chernobyl - A Masterclass in Perspective"
        ] {
            XCTAssertTrue(PicksFilter.allows(title: title), title)
        }
    }

    // MARK: - A day

    func testADayHasFifteenDifferentVideosAndTwoFromOutside() {
        let day = edition(PicksState())
        XCTAssertEqual(day.all.count, PicksEdition.size)
        XCTAssertEqual(Set(day.all.map(\.id)).count, PicksEdition.size)
        XCTAssertEqual(day.all.filter(\.isOutside).count, 2)
        XCTAssertEqual(Set(day.all.map(\.channelID)).count, PicksEdition.size, "one video per channel")
        XCTAssertEqual(day.tonight.compactMap(\.seconds).map { PickLength(seconds: $0) }, [.short, .half, .long])
        XCTAssertTrue(day.tonight.allSatisfy { !$0.isOutside })
        XCTAssertEqual([day.makeYourOwn.count, day.documentaries.count, day.stories.count], [4, 4, 3])
    }

    func testTheSameDayIsChosenTheSameAndTheNextOneBringsNewVideos() {
        var state = PicksState()
        let first = edition(state)
        XCTAssertEqual(first, edition(state))
        state.show(first)
        let second = edition(state, day: "2026-12-26")
        XCTAssertTrue(Set(first.all.map(\.id)).isDisjoint(with: second.all.map(\.id)))
        XCTAssertEqual(second.all.count, PicksEdition.size)
    }

    func testOtherThreesComeFromTheSameFifteen() {
        let day = edition(PicksState())
        let pages = day.tonightPages
        XCTAssertEqual(pages.count, 5)
        XCTAssertEqual(pages.first, day.tonight)
        XCTAssertTrue(pages.allSatisfy { $0.count == 3 })
        XCTAssertEqual(Set(pages.flatMap { $0 }.map(\.id)), Set(day.all.map(\.id)))
    }

    func testAskingForLessAndMoreChangesTheMix() {
        func share(_ amount: PickAmount) -> Int {
            var state = PicksState()
            state.amounts[PickTheme.business.rawValue] = amount
            return (0..<20).reduce(0) { sum, day in
                sum + edition(state, day: "day \(day)").makeYourOwn.filter { $0.theme == .business }.count
            }
        }
        XCTAssertLessThanOrEqual(share(.less), share(.some))
        XCTAssertGreaterThanOrEqual(share(.more), share(.some))

        var state = PicksState()
        state.amounts[PickTheme.documentaries.rawValue] = .less
        for theme in [PickTheme.soloTrips, .mysteries, .talks] { state.amounts[theme.rawValue] = .more }
        let day = edition(state)
        XCTAssertEqual(day.all.count, PicksEdition.size)
        XCTAssertEqual(day.documentaries.count, 3)
    }

    func testRemovedChannelsAndSkippedVideosNeverComeBack() {
        var state = PicksState()
        let gone = PickChannels.starters[0]
        state.removeChannel(gone.id)
        let skipped = edition(state).tonight[0]
        state.record(.notForMe, skipped, now: now)
        for day in 0..<10 {
            let all = edition(state, day: "day \(day)").all
            XCTAssertFalse(all.contains { $0.channelID == gone.id || $0.id == skipped.id })
        }
    }

    func testFewChannelsStillGiveADay() {
        var state = PicksState()
        for channel in PickChannels.starters.dropFirst(3) { state.removeChannel(channel.id) }
        let day = edition(state)
        XCTAssertFalse(day.tonight.isEmpty)
        XCTAssertLessThanOrEqual(day.all.count, PicksEdition.size)
    }

    func testTheDayStartsInTheMorning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        func key(_ day: Int, _ hour: Int) throws -> String {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)))
            return PicksEdition.dayKey(for: date, calendar: calendar)
        }
        XCTAssertEqual(try key(25, 23), "2026-12-25")
        XCTAssertEqual(try key(26, 4), "2026-12-25")
        XCTAssertEqual(try key(26, 5), "2026-12-26")
    }

    func testNotForMeOnOneOfTheThreeMovesAnotherUp() {
        var day = edition(PicksState())
        let gone = day.tonight[1]
        day.remove(gone.id)
        XCTAssertEqual(day.tonight.count, 3)
        XCTAssertEqual(day.all.count, PicksEdition.size - 1)
        XCTAssertFalse(day.all.contains { $0.id == gone.id })
        XCTAssertEqual(Set(day.all.map(\.id)).count, day.all.count)
    }

    // MARK: - Learning

    func testFinishingReplacesHavingStoppedAndForgettingTakesItBack() {
        var state = PicksState()
        let one = video("one")
        state.record(.stopped, one, secondsWatched: 60, now: now)
        state.record(.finished, one, now: now)
        XCTAssertEqual(state.events.map(\.kind), [.finished])
        state.forget(state.events[0])
        XCTAssertTrue(state.events.isEmpty)
        XCTAssertEqual(PicksTaste(state: state, now: now).channel(one.channelID), 0)
    }

    func testTasteFollowsWhatWasFinishedAndSkipped() {
        var state = PicksState()
        let liked = PickChannels.starters[0], disliked = PickChannels.starters[8]
        state.record(.finished, video("a", channel: liked), now: now)
        state.record(.notForMe, video("b", channel: disliked), now: now)
        let taste = PicksTaste(state: state, now: now)
        XCTAssertGreaterThan(taste.channel(liked.id), 0)
        XCTAssertLessThan(taste.channel(disliked.id), 0)
        XCTAssertGreaterThan(taste.theme(liked.theme), taste.theme(disliked.theme))
    }

    func testErasingKeepsWhatTheViewerSetAndSaved() {
        var state = PicksState()
        state.amounts[PickTheme.talks.rawValue] = .less
        state.setSaved(true, video("kept"), now: now)
        state.setPosition(100, for: "other")
        state.show(PicksEdition(day: "d", tonight: [video("shown")]))
        state.eraseLearned()
        XCTAssertTrue(state.events.isEmpty && state.positions.isEmpty && state.shownIDs.isEmpty)
        XCTAssertEqual(state.saved.map(\.id), ["kept"])
        XCTAssertEqual(state.amount(of: .talks), .less)
    }

    func testReasonsAreOnlySaidWhenTrue() {
        var state = PicksState()
        let casey = PickChannels.starters[0]
        let plain = PicksWords.reasons(for: video("a", channel: casey), state: state, now: now)
        XCTAssertEqual(plain, [casey.about, "Short enough for a weeknight"])
        state.record(.finished, video("b", channel: casey), now: now)
        state.record(.finished, video("c", channel: casey), now: now)
        XCTAssertTrue(PicksWords.reasons(for: video("a", channel: casey), state: state, now: now)
            .contains("You finished two from Casey Neistat this month"))
        let later = now.addingTimeInterval(40 * 86_400)
        XCTAssertFalse(PicksWords.reasons(for: video("a", channel: casey), state: state, now: later)
            .contains { $0.contains("this month") })
    }

    func testNothingIsWorkedOutFromOneVideo() {
        var state = PicksState()
        state.record(.finished, video("a"), now: now)
        XCTAssertEqual(PicksWords.workedOut(state), [])
        state.record(.finished, video("b"), now: now)
        XCTAssertEqual(PicksWords.workedOut(state),
                       ["You finish videos about people building a life.", "You come back to Casey Neistat."])
    }

    func testAVideoStoppedThisWeekIsNotCalledDropped() {
        var state = PicksState()
        for id in ["a", "b", "c"] { state.record(.stopped, video(id), secondsWatched: 60, now: now) }
        XCTAssertEqual(PicksWords.workedOut(state, now: now), [])
        XCTAssertEqual(
            PicksWords.workedOut(state, now: now.addingTimeInterval(8 * 86_400)),
            ["You often drop videos about people building a life."]
        )
    }

    func testLengthsInWords() {
        XCTAssertEqual(PickLength.text(547), "9 min")
        XCTAssertEqual(PickLength.text(69 * 60), "1 h 9 min")
        XCTAssertEqual(PickLength.text(3_600), "1 h")
        XCTAssertEqual(PickLength.label(13 * 60), "Under 15 minutes")
        XCTAssertEqual(PickLength.label(32 * 60), "Half an hour")
        XCTAssertEqual(PickLength.label(129 * 60), "A long one")
    }

    // MARK: - Stills

    func testBlackBarsAreCutOffAndDarkPicturesAreNot() throws {
        func picture(_ draw: (CGContext) -> Void) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
            context.setFillColor(CGColor(red: 0.8, green: 0.5, blue: 0.2, alpha: 1))
            draw(context)
            return try XCTUnwrap(context.makeImage())
        }
        let wide = try picture { $0.fill(CGRect(x: 0, y: 92, width: 1280, height: 536)) }
        let cut = try XCTUnwrap(BlackBars.content(of: wide))
        XCTAssertEqual(cut.width, 1280)
        XCTAssertGreaterThan(cut.minY, 91)
        XCTAssertLessThan(cut.minY, 112)
        let old = try picture { $0.fill(CGRect(x: 160, y: 0, width: 960, height: 720)) }
        XCTAssertEqual(try XCTUnwrap(BlackBars.content(of: old)).height, 720)
        XCTAssertNil(BlackBars.content(of: try picture { $0.fill(CGRect(x: 0, y: 0, width: 1280, height: 720)) }))
        XCTAssertNil(BlackBars.content(of: try picture { $0.fill(CGRect(x: 0, y: 0, width: 1280, height: 500)) }))
        XCTAssertNil(BlackBars.content(of: try picture { $0.fillEllipse(in: CGRect(x: 600, y: 330, width: 60, height: 60)) }))
    }

    // MARK: - Keeping it

    func testStateSurvivesSavingAndOldFilesStillOpen() throws {
        var state = ProfileState()
        state.picks.setSaved(true, video("kept"), now: now)
        state.picks.show(edition(PicksState()))
        state.picks.amounts[PickTheme.business.rawValue] = .more
        let copy = try JSONDecoder().decode(ProfileState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(copy, state)
        let old = try JSONDecoder().decode(ProfileState.self, from: Data(#"{"watchProgress":[],"library":[]}"#.utf8))
        XCTAssertEqual(old.picks, PicksState())
        let odd = #"{"picks":{"amounts":{"talks":"loads"},"shownIDs":["a"],"events":7}}"#
        XCTAssertEqual(try JSONDecoder().decode(ProfileState.self, from: Data(odd.utf8)).picks.shownIDs, ["a"])
    }

    func testPlayerMessages() {
        XCTAssertEqual(YouTubePlayerEvent(message: ["time", 12.5, 600]), .time(seconds: 12.5, duration: 600))
        XCTAssertEqual(YouTubePlayerEvent(message: ["error", 150]), .failed(code: 150))
        XCTAssertEqual(YouTubePlayerEvent(message: ["ended"]), .ended)
        XCTAssertNil(YouTubePlayerEvent(message: "time"))
        XCTAssertNil(YouTubePlayerWebView.page(videoID: "x');alert(1)//", startSeconds: 0))
        XCTAssertTrue(YouTubePlayerWebView.page(videoID: "gB156bGX_5Y", startSeconds: 30)?.contains("start:30") == true)
    }
}

/// Picks end to end, with YouTube played by a stub.
@MainActor
final class PicksModelTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        MockURLProtocol.reset()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeModel(now: @escaping @Sendable () -> Date) async throws -> (PicksModel, ProfileManager) {
        let manager = ProfileManager(store: LocalStore(baseDirectory: folder))
        try await manager.bootstrap()
        let model = PicksModel(
            manager: manager,
            client: PicksFeedClient(session: MockURLProtocol.makeSession()),
            cache: PicksCache(directory: folder.appendingPathComponent("cache")),
            now: now
        )
        return (model, manager)
    }

    private nonisolated static func answer(_ request: MockURLProtocol.CapturedRequest) -> MockURLProtocol.Stub {
        let url = request.url.absoluteString
        if url.contains("/embed/") {
            let minutes = 8 + (Int(url.suffix(1)) ?? 0) * 7
            return .json(#"previewPlayabilityStatus\":{\"status\":\"OK\",\"playableInEmbed\":true} videoDurationSeconds\":\"\#(minutes * 60)\",\"#)
        }
        let channel = url.suffix(6), popular = url.contains("UULP")
        let entries = (0..<8).map { index in
            "<entry><yt:videoId>\(channel)\(popular ? "p" : "n")\(index)</yt:videoId><title>Story \(index)</title>"
                + "<published>2026-0\(index + 1)-01T00:00:00+00:00</published><media:statistics views=\"\(index * 100)\"/></entry>"
        }.joined()
        return .json("<feed xmlns:yt=\"a\" xmlns:media=\"b\">\(entries)</feed>")
    }

    func testMakesOneDayAndKeepsItUntilTheNext() async throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_798_200_000))
        MockURLProtocol.setHandler { Self.answer($0) }
        let (model, manager) = try await makeModel { clock.now }
        await model.prepare()
        let first = try XCTUnwrap(model.edition)
        XCTAssertEqual(first.all.count, PicksEdition.size)
        XCTAssertEqual(model.phase, .idle)

        await model.prepare()
        XCTAssertEqual(model.edition, first)

        clock.now.addTimeInterval(86_400)
        await model.prepare()
        let second = try XCTUnwrap(model.edition)
        XCTAssertNotEqual(second.day, first.day)
        XCTAssertTrue(Set(first.all.map(\.id)).isDisjoint(with: second.all.map(\.id)))
        XCTAssertEqual(manager.picks.shownIDs.count, 30)
    }

    func testNoAnswerFromYouTubeKeepsYesterdaysPage() async throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_798_200_000))
        MockURLProtocol.setHandler { _ in .init(error: URLError(.notConnectedToInternet)) }
        let (model, _) = try await makeModel { clock.now }
        await model.prepare()
        XCTAssertEqual(model.phase, .unreachable)
        XCTAssertNil(model.edition)

        MockURLProtocol.setHandler { Self.answer($0) }
        await model.prepare()
        let first = try XCTUnwrap(model.edition)

        MockURLProtocol.setHandler { _ in .init(error: URLError(.notConnectedToInternet)) }
        clock.now.addTimeInterval(86_400)
        await model.prepare()
        XCTAssertEqual(model.edition, first)
    }

    func testStoppingEarlyIsRememberedAndNearlyFinishedCountsAsFinished() async throws {
        let (model, manager) = try await makeModel { Date() }
        let video = PickVideo(id: "a", title: "A", channelID: "c", channelName: "C", theme: .talks, seconds: 600)
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<200 where !done() { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        model.stopped(video, at: 4, duration: 600)
        model.stopped(video, at: 120, duration: 600)
        try await settle { !manager.picks.events.isEmpty }
        XCTAssertEqual(manager.picks.events.map(\.kind), [.stopped])
        XCTAssertEqual(manager.picks.positions["a"], 120)
        model.stopped(video, at: 580, duration: 600)
        try await settle { manager.picks.events.first?.kind == .finished }
        XCTAssertEqual(manager.picks.events.map(\.kind), [.finished])
        XCTAssertNil(manager.picks.positions["a"])
    }

    func testChangesMadeAtTheSameTimeAllArrive() async throws {
        let (_, manager) = try await makeModel { Date() }
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { @MainActor in try? await manager.updatePicks { $0.shownIDs.append("\(index)") } }
                group.addTask { @MainActor in try? await manager.recordRecentSearch("search \(index % 4)") }
            }
        }
        XCTAssertEqual(Set(manager.picks.shownIDs).count, 20)
        XCTAssertEqual(manager.recentSearches.count, 4)
    }

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }
}
