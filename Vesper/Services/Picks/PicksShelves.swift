import Foundation

/// A video the viewer saved, for the Library.
public struct SavedPick: Codable, Hashable, Identifiable, Sendable {
    public var video: PickVideo
    public var date: Date

    public var id: String { video.id }

    init(video: PickVideo, date: Date) {
        self.video = video
        self.date = date
    }
}

/// A video that was played, whether or not to the end.
public struct WatchedPick: Codable, Hashable, Identifiable, Sendable {
    public var video: PickVideo
    public var date: Date
    public var isFinished: Bool

    public var id: String { video.id }
}

/// A video that was stopped partway.
struct StartedPick: Hashable, Identifiable, Sendable {
    let video: PickVideo
    let seconds: Int
    let date: Date

    var id: String { video.id }

    var minutesLeft: Int? {
        video.seconds.map { max(1, Int((Double($0 - seconds) / 60).rounded())) }
    }

    var fraction: Double {
        guard let length = video.seconds, length > 0 else { return 0 }
        return min(1, Double(seconds) / Double(length))
    }

    var label: String { minutesLeft.map { "\($0) min left" } ?? "Resume" }
}

/// Videos on the pages they share with films and series.
extension PicksState {
    func status(of video: PickVideo) -> LibraryStatus {
        if positions[video.id] != nil { return .watching }
        return isFinished(video.id) ? .watched : .notStarted
    }

    func isFinished(_ videoID: String) -> Bool {
        watched.contains { $0.isFinished && $0.id == videoID }
    }

    /// Watched to the end, the latest first.
    var finished: [PickVideo] {
        watched.filter(\.isFinished).map(\.video)
    }

    /// "Today", "Yesterday", "3 Dec", each with what was watched then.
    func watchedByDay(now: Date, calendar: Calendar = .current) -> [(day: String, videos: [PickVideo])] {
        var days: [(day: String, videos: [PickVideo])] = []
        for item in watched {
            let day = PicksWords.day(item.date, now: now, calendar: calendar)
            if days.last?.day == day {
                days[days.count - 1].videos.append(item.video)
            } else {
                days.append((day, [item.video]))
            }
        }
        return days
    }

    /// For "Continue Watching", the latest first.
    var started: [StartedPick] {
        // A finished video has a position again once it is watched again.
        events.filter { $0.kind == .stopped || $0.kind == .finished }
            .compactMap { event in
                positions[event.video.id].map { StartedPick(video: event.video, seconds: $0, date: event.date) }
            }
            .sorted { $0.date > $1.date }
    }

    /// The saved video that has waited the longest.
    var savedForLater: PickVideo? {
        saved.filter { status(of: $0.video) == .notStarted }.min { $0.date < $1.date }?.video
    }

    /// One of today's videos the viewer has done nothing with yet, for the
    /// rows of three on other pages.
    var notSeenYet: PickVideo? {
        let known = Set(events.map(\.video.id)).union(saved.map(\.id)).union(positions.keys)
            .union(watched.map(\.id)).union(loved.map(\.id))
        return edition?.all.first { !known.contains($0.id) }
    }
}

/// Finds videos among everything the viewer's channels have in their feeds.
enum PicksSearch {
    static func matches(
        _ query: String,
        channels: [PickChannel],
        feeds: [String: PickChannelFeed],
        lengths: [String: Int],
        saved: [PickVideo] = []
    ) -> [PickVideo] {
        let wanted = words(query)
        guard !wanted.isEmpty, query.trimmingCharacters(in: .whitespaces).count > 1 else { return [] }
        var found: [(video: PickVideo, score: Int, views: Int)] = []
        var seen = Set<String>()

        func consider(_ video: PickVideo, views: Int) {
            let title = words(video.title), channel = words(video.channelName)
            let isInTitle = wanted.allSatisfy { word in title.contains { $0.hasPrefix(word) } }
            guard isInTitle || wanted.allSatisfy({ word in (title + channel).contains { $0.hasPrefix(word) } }),
                  seen.insert(video.id).inserted else { return }
            let score = isInTitle ? 100 + SearchRanking.score(video.title, query: wanted.joined(separator: " ")) : 0
            found.append((video, score, views))
        }

        for video in saved { consider(video, views: .max) }
        for channel in channels {
            for entry in feeds[channel.id]?.entries ?? [] where PicksFilter.allows(title: entry.title) {
                if let seconds = lengths[entry.id], !PicksFilter.allows(seconds: seconds) { continue }
                consider(PickVideo(entry, of: channel, seconds: lengths[entry.id]), views: entry.views)
            }
        }
        return found.sorted { ($0.score, $0.views, $0.video.id) > ($1.score, $1.views, $1.video.id) }.map(\.video)
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
    }
}
