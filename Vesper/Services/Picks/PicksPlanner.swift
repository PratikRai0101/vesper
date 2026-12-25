import Foundation

/// Chooses a day of Picks out of what the channels published. Everything runs
/// on the iPad and the same input gives the same day.
struct PicksPlanner: Sendable {
    let state: PicksState
    let feeds: [String: PickChannelFeed]
    let day: String
    let now: Date

    struct Candidate: Hashable, Sendable {
        var video: PickVideo
        var score: Double
    }

    // MARK: - Ranking

    /// All videos that may be shown today, best first.
    func candidates(lengths: [String: Int]) -> [Candidate] {
        let taste = PicksTaste(state: state, now: now)
        let shown = Set(state.shownIDs)
        let known = Set(state.events.map(\.video.id)).union(state.saved.map(\.id))
        var result: [Candidate] = []

        for channel in state.channels + PickChannels.outside where !state.removedChannelIDs.contains(channel.id) {
            guard let feed = feeds[channel.id] else { continue }
            let typical = Self.median(feed.entries.map(\.views))
            for entry in feed.entries {
                guard !shown.contains(entry.id), !known.contains(entry.id),
                      PicksFilter.allows(title: entry.title) else { continue }
                if let seconds = lengths[entry.id], !PicksFilter.allows(seconds: seconds) { continue }
                let video = PickVideo(
                    id: entry.id,
                    title: PickFeedParser.tidyTitle(entry.title, channelName: channel.name),
                    channelID: channel.id,
                    channelName: channel.name,
                    theme: channel.theme,
                    published: entry.published,
                    seconds: lengths[entry.id],
                    isOutside: channel.isOutside
                )
                result.append(Candidate(
                    video: video,
                    score: score(entry, channel: channel, typicalViews: typical, taste: taste)
                ))
            }
        }
        return result.sorted { ($0.score, $0.video.id) > ($1.score, $1.video.id) }
    }

    private func score(_ entry: PickFeedEntry, channel: PickChannel, typicalViews: Double, taste: PicksTaste) -> Double {
        let days = entry.published.map { max(0, now.timeIntervalSince($0) / 86_400) } ?? 3_650
        // New videos first, for a few weeks; after that age does not matter.
        let fresh = 0.45 * exp(-days / 14)
        // Better liked than this channel's usual, whatever its size.
        let craft = 0.12 * min(2, max(-2, log2(max(1, Double(entry.views)) / typicalViews)))
        let wish = channel.isOutside ? 0 : 0.6 * (state.amount(of: channel.theme).weight - 1)
        let learned = taste.channel(channel.id) + (channel.isOutside ? 0 : taste.theme(channel.theme))
        // Turns the order over a little every day, so good older videos of
        // every channel get their turn.
        return fresh + craft + wish + learned + 0.9 * Self.chance("\(day)|\(entry.id)")
    }

    static func median(_ values: [Int]) -> Double {
        guard !values.isEmpty else { return 1 }
        return Double(max(1, values.sorted()[values.count / 2]))
    }

    /// A number from 0 to 1 that depends only on `text`.
    static func chance(_ text: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        return Double(hash % 1_000_000) / 1_000_000
    }

    // MARK: - Composing the page

    private enum Row: CaseIterable {
        case makeYourOwn, documentaries, stories

        init(_ theme: PickTheme) {
            switch theme {
            case .buildingALife, .business, .designAndFilm: self = .makeYourOwn
            case .documentaries: self = .documentaries
            case .soloTrips, .mysteries, .talks: self = .stories
            }
        }

        var themes: [PickTheme] { PickTheme.allCases.filter { Row($0) == self } }
        var usualSize: Double {
            switch self {
            case .makeYourOwn, .documentaries: return 4
            case .stories: return 3
            }
        }
    }

    /// Cards per row: 4, 4 and 3 usually. Asking for more or less of a row's
    /// themes moves one card at most, so the page keeps its shape.
    private func rowSizes() -> [Row: Int] {
        var sizes: [Row: Int] = [:]
        for row in Row.allCases {
            let weights = row.themes.map { state.amount(of: $0).weight }
            let average = weights.reduce(0, +) / Double(weights.count)
            sizes[row] = min(5, max(3, Int((row.usualSize * (0.75 + 0.25 * average)).rounded())))
        }
        while sizes.values.reduce(0, +) > 11, let row = Row.allCases.max(by: { sizes[$0]! < sizes[$1]! }) {
            sizes[row]! -= 1
        }
        while sizes.values.reduce(0, +) < 11,
              let row = Row.allCases.filter({ sizes[$0]! < 5 }).max(by: { average($0) < average($1) }) {
            sizes[row]! += 1
        }
        return sizes
    }

    private func average(_ row: Row) -> Double {
        row.themes.map { state.amount(of: $0).weight }.reduce(0, +) / Double(row.themes.count)
    }

    /// Fills the page from videos whose length is known. The best video of each
    /// length goes into "Three for tonight", each about something else.
    func edition(from candidates: [Candidate]) -> PicksEdition {
        let ready = candidates.map(\.video).filter { $0.seconds.map(PicksFilter.allows(seconds:)) ?? false }
        var used = Set<String>()
        var channels: [String: Int] = [:]
        var outside = 0

        func take(perChannel: Int = 1, where fits: (PickVideo) -> Bool) -> PickVideo? {
            guard let video = ready.first(where: {
                !used.contains($0.id)
                    && channels[$0.channelID, default: 0] < perChannel
                    && (!$0.isOutside || outside < 2)
                    && fits($0)
            }) else { return nil }
            used.insert(video.id)
            channels[video.channelID, default: 0] += 1
            if video.isOutside { outside += 1 }
            return video
        }

        /// One video per channel; a second one only when there is no other way.
        func takeAny(where fits: (PickVideo) -> Bool) -> PickVideo? {
            take(where: fits) ?? take(perChannel: 2, where: fits)
        }

        var tonight: [PickVideo] = []
        for length in PickLength.allCases {
            let rows = Set(tonight.map { Row($0.theme) })
            let ideal: (PickVideo) -> Bool = { !$0.isOutside && length.ideal.contains($0.seconds ?? 0) }
            let close: (PickVideo) -> Bool = { !$0.isOutside && PickLength(seconds: $0.seconds ?? 0) == length }
            if let video = take(where: { ideal($0) && !rows.contains(Row($0.theme)) })
                ?? take(where: ideal) ?? takeAny(where: close) {
                tonight.append(video)
            }
        }

        let feature = takeAny { !$0.isOutside && $0.theme == .buildingALife }
            ?? takeAny { !$0.isOutside && Row($0.theme) == .makeYourOwn }

        var rows: [Row: [PickVideo]] = [:]
        let sizes = rowSizes()
        // One from outside in each of two rows.
        for row in [Row.documentaries, .stories] {
            if let video = take(where: { $0.isOutside && Row($0.theme) == row }) { rows[row, default: []].append(video) }
        }
        for row in Row.allCases {
            var picked: [PickVideo] = []
            while picked.count + rows[row, default: []].count < sizes[row]! {
                // Go around the row's themes before repeating one.
                let seen = Dictionary(grouping: picked, by: \.theme).mapValues(\.count)
                let fewest = row.themes.map { seen[$0, default: 0] }.min() ?? 0
                let inRow: (PickVideo) -> Bool = { !$0.isOutside && Row($0.theme) == row }
                guard let video = take(where: { inRow($0) && seen[$0.theme, default: 0] == fewest }) ?? takeAny(where: inRow)
                else { break }
                picked.append(video)
            }
            rows[row] = picked + rows[row, default: []]
        }

        return PicksEdition(
            day: day,
            tonight: tonight,
            makeYourOwn: rows[.makeYourOwn] ?? [],
            feature: feature,
            documentaries: rows[.documentaries] ?? [],
            stories: rows[.stories] ?? []
        )
    }

    /// The videos worth asking a length for: the best few of every channel, so
    /// the page can be filled without asking about hundreds.
    static func toMeasure(_ candidates: [Candidate], perChannel: Int, limit: Int) -> [String] {
        var channels: [String: Int] = [:]
        var ids: [String] = []
        for candidate in candidates {
            guard channels[candidate.video.channelID, default: 0] < perChannel else { continue }
            channels[candidate.video.channelID, default: 0] += 1
            if candidate.video.seconds == nil { ids.append(candidate.video.id) }
            if ids.count == limit { break }
        }
        return ids
    }
}

/// What the viewer's own actions say about channels and themes.
struct PicksTaste: Sendable {
    private var channels: [String: Double] = [:]
    private var themes: [PickTheme: Double] = [:]

    init(state: PicksState, now: Date) {
        for event in state.events {
            let days = max(0, now.timeIntervalSince(event.date) / 86_400)
            let value = Self.value(event) * exp(-days / 90)
            channels[event.video.channelID, default: 0] += value
            if !event.video.isOutside { themes[event.video.theme, default: 0] += value }
        }
    }

    private static func value(_ event: PickEvent) -> Double {
        switch event.kind {
        case .finished: return 1
        case .saved: return 0.7
        case .stopped:
            // Half an evening with a video is no dislike.
            let share = Double(event.secondsWatched ?? 0) / Double(max(1, event.video.seconds ?? 1))
            return share >= 0.5 ? 0.2 : -0.4
        case .notForMe: return -1.5
        }
    }

    func channel(_ id: String) -> Double { 0.6 * tanh(channels[id, default: 0] / 2) }
    func theme(_ theme: PickTheme) -> Double { 0.4 * tanh(themes[theme, default: 0] / 5) }
}
