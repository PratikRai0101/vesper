import Foundation
import Observation

/// Builds and holds the active Profile's Picks.
@MainActor
@Observable
final class PicksModel {
    enum Phase: Equatable {
        case idle
        case preparing
        /// YouTube did not answer and there is nothing from today to show.
        case unreachable
        /// Every channel was removed, or everything they made was shown.
        case empty
    }

    private(set) var phase: Phase = .idle

    @ObservationIgnored private let manager: ProfileManager
    @ObservationIgnored private let client: PicksFeedClient
    @ObservationIgnored private let cache: PicksCache
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var workID = 0

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        manager: ProfileManager,
        client: PicksFeedClient = PicksFeedClient(),
        cache: PicksCache = PicksCache(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.manager = manager
        self.client = client
        self.cache = cache
        self.now = now
    }

    var state: PicksState { manager.picks }

    /// Today's Picks. Yesterday's page stays up while today's is made and when
    /// YouTube cannot be reached.
    var edition: PicksEdition? { state.edition }

    var today: String { PicksEdition.dayKey(for: now()) }

    // MARK: - Today

    /// Makes today's Picks unless they are there already.
    func prepare() async {
        if edition?.day == today {
            phase = .idle
            return
        }
        await run(fresh: false)
    }

    /// Chooses again for today, after the viewer changed what they want. What
    /// was on the page may stay on it, so this is no way to scroll on forever.
    func chooseAgain() async {
        await run(fresh: true)
    }

    private func run(fresh: Bool) async {
        if fresh {
            work?.cancel()
            work = nil
        }
        if let work {
            await work.value
            return
        }
        guard let profileID = manager.activeProfileID else { return }
        phase = .preparing
        workID += 1
        let id = workID
        let task = Task { await self.build(profileID: profileID, choosingAgain: fresh, id: id) }
        work = task
        await task.value
        if workID == id { work = nil }
    }

    private func build(profileID: UUID, choosingAgain: Bool, id: Int) async {
        let date = now()
        var base = manager.picks
        if choosingAgain, let onPage = base.edition?.all.map(\.id) {
            base.shownIDs.removeAll(where: onPage.contains)
        }
        let (feeds, isReachable) = await loadFeeds(for: base.channels + PickChannels.outside, date: date)
        guard !Task.isCancelled else { return }
        // A page of videos that cannot play is worse than yesterday's.
        guard !feeds.isEmpty, isReachable else {
            finish(.unreachable, id: id)
            return
        }

        let planner = PicksPlanner(state: base, feeds: feeds, day: PicksEdition.dayKey(for: date), now: date)
        var lengths = await cache.lengths()
        var edition = PicksEdition(day: planner.day)
        var answered = false
        // The best two of every channel nearly always fill the page. A viewer
        // with few channels needs a deeper look.
        for (perChannel, limit) in [(2, 60), (5, 60), (12, 90)] {
            let ids = PicksPlanner.toMeasure(planner.candidates(lengths: lengths), perChannel: perChannel, limit: limit)
            let measured = await client.lengths(videoIDs: ids)
            guard !Task.isCancelled else { return }
            answered = answered || ids.isEmpty || !measured.isEmpty
            guard answered else { break }
            await cache.store(lengths: measured)
            lengths.merge(measured) { _, new in new }
            edition = planner.edition(from: planner.candidates(lengths: lengths))
            if edition.all.count >= PicksEdition.size { break }
        }

        guard manager.activeProfileID == profileID, !Task.isCancelled else {
            finish(.idle, id: id)
            return
        }
        guard answered, !edition.all.isEmpty else {
            finish(answered ? .empty : .unreachable, id: id)
            return
        }
        try? await manager.updatePicks(for: profileID) { $0.show(edition) }
        VesperImageCache.shared.prefetch(urls: edition.tonight.compactMap(\.artworkURLs.first))
        finish(.idle, id: id)
    }

    private func finish(_ phase: Phase, id: Int) {
        guard workID == id else { return }
        self.phase = phase
    }

    /// Feeds from disk, renewed when they are half a day old. An old feed is
    /// better than none; `isReachable` is false when nothing could be renewed.
    private func loadFeeds(
        for channels: [PickChannel], date: Date
    ) async -> (feeds: [String: PickChannelFeed], isReachable: Bool) {
        var feeds = await cache.feeds()
        let old = channels.filter {
            guard let feed = feeds[$0.id] else { return true }
            return date.timeIntervalSince(feed.fetchedAt) > PicksCache.feedLifetime
        }
        guard !old.isEmpty else { return (feeds, true) }
        let client = client
        let renewed = await withTaskGroup(of: (String, PickChannelFeed?).self) { group in
            var waiting = old.makeIterator()
            var result: [String: PickChannelFeed] = [:]
            for _ in 0..<6 {
                guard let channel = waiting.next() else { break }
                group.addTask { (channel.id, try? await client.feed(channelID: channel.id, now: date)) }
            }
            for await (id, feed) in group {
                result[id] = feed
                if !Task.isCancelled, let next = waiting.next() {
                    group.addTask { (next.id, try? await client.feed(channelID: next.id, now: date)) }
                }
            }
            return result
        }
        if !renewed.isEmpty { await cache.store(feeds: renewed) }
        feeds.merge(renewed) { _, new in new }
        return (feeds, !renewed.isEmpty)
    }

    // MARK: - Channels

    /// The best other videos of the same channel.
    func others(from video: PickVideo, count: Int = 2) async -> [PickVideo] {
        guard let channel = PickChannels.channel(id: video.channelID, in: state) else { return [] }
        let feeds = await loadFeeds(for: [channel], date: now()).feeds
        guard let feed = feeds[channel.id] else { return [] }
        var only = PicksState()
        only.addedChannels = [channel]
        only.events = state.events
        let planner = PicksPlanner(state: only, feeds: [channel.id: feed], day: today, now: now())
        var lengths = await cache.lengths()
        func best() -> [PickVideo] {
            planner.candidates(lengths: lengths).map(\.video).filter { $0.id != video.id }
        }
        let unknown = best().prefix(count + 2).filter { $0.seconds == nil }.map(\.id)
        let measured = await client.lengths(videoIDs: unknown)
        await cache.store(lengths: measured)
        lengths.merge(measured) { _, new in new }
        return Array(best().filter { $0.seconds != nil }.prefix(count))
    }

    /// Videos with these words, from the channels Picks come from. The words
    /// stay on the iPad; YouTube is only asked how long the found ones are.
    func search(_ query: String, limit: Int = 12) async -> [PickVideo] {
        let state = state
        let channels = state.channels + PickChannels.outside.filter { !state.removedChannelIDs.contains($0.id) }
        var feeds = await cache.feeds()
        if feeds.isEmpty {
            feeds = await loadFeeds(for: channels, date: now()).feeds
        }
        let lengths = await cache.lengths()
        guard !Task.isCancelled else { return [] }
        let found = PicksSearch.matches(
            query, channels: channels, feeds: feeds, lengths: lengths, saved: state.saved.map(\.video)
        ).prefix(limit + 6)
        let measured = await client.lengths(videoIDs: found.filter { $0.seconds == nil }.map(\.id))
        guard !Task.isCancelled else { return [] }
        await cache.store(lengths: measured)
        return Array(found.compactMap { video in
            var video = video
            video.seconds = video.seconds ?? measured[video.id]
            return video.seconds.map(PicksFilter.allows(seconds:)) == true ? video : nil
        }.prefix(limit))
    }

    /// Takes a video out of "Continue Watching".
    func forgetPosition(of video: PickVideo) {
        change { $0.setPosition(nil, for: video.id) }
    }

    func addChannel(_ input: String) async throws -> PickChannel {
        var channel = try await client.findChannel(input)
        if let known = PickChannels.channel(id: channel.id, in: state) {
            channel = known
            channel.isOutside = false
        }
        let found = channel
        try await manager.updatePicks { $0.addChannel(found) }
        return found
    }

    // MARK: - What the viewer does

    func setSaved(_ isSaved: Bool, _ video: PickVideo) {
        change { [date = now()] in $0.setSaved(isSaved, video, now: date) }
    }

    func notForMe(_ video: PickVideo) {
        setNotForMe(true, video)
    }

    func setNotForMe(_ isNotForMe: Bool, _ video: PickVideo) {
        change { [date = now()] in $0.setNotForMe(isNotForMe, video, now: date) }
    }

    func setLoved(_ isLoved: Bool, _ video: PickVideo) {
        change { [date = now()] in $0.setLoved(isLoved, video, now: date) }
    }

    func removeWatched(_ video: PickVideo) {
        change { $0.removeWatched(video.id) }
    }

    /// Playback moved on. Kept often enough that a closed app loses little.
    func setPosition(_ seconds: Int, of video: PickVideo) {
        change { [date = now()] in $0.keepPlace(seconds, of: video, now: date) }
    }

    func finished(_ video: PickVideo) {
        change { [date = now()] in
            $0.record(.finished, video, now: date)
            $0.setPosition(nil, for: video.id)
        }
    }

    /// The player was closed early. A look of a few seconds says nothing.
    func stopped(_ video: PickVideo, at seconds: Int, duration: Int) {
        guard duration > 0 else { return }
        if Double(seconds) >= Double(duration) * 0.92 {
            finished(video)
        } else if seconds >= 10 {
            change { [date = now()] in $0.keepPlace(seconds, of: video, now: date) }
        }
    }

    func change(_ change: @escaping (inout PicksState) -> Void) {
        Task { try? await manager.updatePicks(change) }
    }
}
