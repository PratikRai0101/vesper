import Foundation

/// What a Pick is about. The viewer sets how much of each they want.
public enum PickTheme: String, Codable, CaseIterable, Sendable, Hashable {
    case buildingALife
    case business
    case designAndFilm
    case soloTrips
    case mysteries
    case documentaries
    case talks

    var name: String {
        switch self {
        case .buildingALife: return "People building a life"
        case .business: return "Business and personal brand"
        case .designAndFilm: return "Design, film and photography"
        case .soloTrips: return "Solo trips and far-off places"
        case .mysteries: return "Mysteries and true stories"
        case .documentaries: return "Documentaries"
        case .talks: return "Talks that push you"
        }
    }

    /// Finishes "You finished three …" and "You asked for more …".
    var plural: String {
        switch self {
        case .buildingALife: return "videos about people building a life"
        case .business: return "videos about building a business"
        case .designAndFilm: return "videos about design and film"
        case .soloTrips: return "trips to far-off places"
        case .mysteries: return "true stories"
        case .documentaries: return "documentaries"
        case .talks: return "talks"
        }
    }
}

public enum PickAmount: String, Codable, CaseIterable, Sendable, Hashable {
    case less, some, more

    var name: String {
        switch self {
        case .less: return "Less"
        case .some: return "Some"
        case .more: return "More"
        }
    }

    var weight: Double {
        switch self {
        case .less: return 0.25
        case .some: return 1
        case .more: return 1.8
        }
    }
}

/// A YouTube channel Picks are taken from.
public struct PickChannel: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var theme: PickTheme
    /// One true sentence about what this channel makes, shown under "Why this
    /// is here". Channels the viewer added have none.
    public var about: String?
    /// Channels outside the seven themes. Two Picks a day come from these.
    public var isOutside: Bool

    init(_ id: String, _ name: String, _ theme: PickTheme, about: String? = nil, isOutside: Bool = false) {
        self.id = id
        self.name = name
        self.theme = theme
        self.about = about
        self.isOutside = isOutside
    }
}

/// One YouTube video.
public struct PickVideo: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var channelID: String
    public var channelName: String
    public var theme: PickTheme
    public var published: Date?
    /// Unknown until YouTube's player was asked for it; feeds leave it out.
    public var seconds: Int?
    /// Set when this Pick is one of the two from outside the usual themes.
    public var isOutside: Bool

    init(
        id: String,
        title: String,
        channelID: String,
        channelName: String,
        theme: PickTheme,
        published: Date? = nil,
        seconds: Int? = nil,
        isOutside: Bool = false
    ) {
        self.id = id
        self.title = title
        self.channelID = channelID
        self.channelName = channelName
        self.theme = theme
        self.published = published
        self.seconds = seconds
        self.isOutside = isOutside
    }

    /// 16:9 stills, best first. Older videos lack the largest one.
    var artworkURLs: [URL] {
        ["maxresdefault", "hq720", "mqdefault"].compactMap {
            URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg")
        }
    }

    /// Sharp enough for a card and there for every video that has HD.
    var cardArtworkURLs: [URL] {
        ["hq720", "mqdefault"].compactMap {
            URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg")
        }
    }

    /// The video's page, which opens in the YouTube app when that is there.
    func youTubeURL(at seconds: Int) -> URL? {
        var parts = URLComponents(string: "https://www.youtube.com/watch")
        parts?.queryItems = [URLQueryItem(name: "v", value: id)]
            + (seconds >= 10 ? [URLQueryItem(name: "t", value: "\(seconds)s")] : [])
        return parts?.url
    }

    init(_ entry: PickFeedEntry, of channel: PickChannel, seconds: Int?) {
        self.init(
            id: entry.id,
            title: PickFeedParser.tidyTitle(entry.title, channelName: channel.name),
            channelID: channel.id,
            channelName: channel.name,
            theme: channel.theme,
            published: entry.published,
            seconds: seconds,
            isOutside: channel.isOutside
        )
    }

    /// "Casey Neistat · 14 min"
    var subline: String {
        [channelName, seconds.map(PickLength.text)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Lengths the way the pages word them.
enum PickLength: Int, CaseIterable, Sendable {
    case short, half, long

    init(seconds: Int) {
        switch seconds {
        case ..<(15 * 60): self = .short
        case ..<(42 * 60): self = .half
        default: self = .long
        }
    }

    /// Eyebrow over a card in "Three for tonight".
    static func label(_ seconds: Int) -> String {
        switch seconds {
        case ..<(15 * 60): return "Under 15 minutes"
        case ..<(25 * 60): return "Twenty minutes"
        case ..<(42 * 60): return "Half an hour"
        case ..<(80 * 60): return "An hour"
        default: return "A long one"
        }
    }

    /// What its label promises: about half an hour, about an hour.
    var ideal: ClosedRange<Int> {
        switch self {
        case .short: return (PicksFilter.shortest)...(15 * 60 - 1)
        case .half: return (22 * 60)...(42 * 60 - 1)
        case .long: return (42 * 60)...(80 * 60 - 1)
        }
    }

    static func text(_ seconds: Int) -> String {
        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Something the viewer did with a Pick. Together these are everything Vesper
/// learns from, and "What Vesper knows" lists each one.
public struct PickEvent: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case finished, saved, notForMe, stopped, loved

        var name: String {
            switch self {
            case .finished: return "Finished"
            case .saved: return "Saved"
            case .notForMe: return "Not for me"
            case .stopped: return "Stopped"
            case .loved: return "Loved"
            }
        }
    }

    public var kind: Kind
    public var video: PickVideo
    public var date: Date
    /// How far playback got, for `stopped`.
    public var secondsWatched: Int?

    public var id: String { "\(kind.rawValue):\(video.id)" }

    init(kind: Kind, video: PickVideo, date: Date, secondsWatched: Int? = nil) {
        self.kind = kind
        self.video = video
        self.date = date
        self.secondsWatched = secondsWatched
    }
}

/// One day of Picks. Stored, so the page is the same all day.
public struct PicksEdition: Codable, Equatable, Sendable {
    /// `yyyy-MM-dd`; a day starts at five in the morning.
    public var day: String
    /// One per length, shortest first.
    public var tonight: [PickVideo]
    public var makeYourOwn: [PickVideo]
    public var feature: PickVideo?
    public var documentaries: [PickVideo]
    public var stories: [PickVideo]

    init(
        day: String,
        tonight: [PickVideo] = [],
        makeYourOwn: [PickVideo] = [],
        feature: PickVideo? = nil,
        documentaries: [PickVideo] = [],
        stories: [PickVideo] = []
    ) {
        self.day = day
        self.tonight = tonight
        self.makeYourOwn = makeYourOwn
        self.feature = feature
        self.documentaries = documentaries
        self.stories = stories
    }

    static let size = 15

    var all: [PickVideo] {
        tonight + makeYourOwn + (feature.map { [$0] } ?? []) + documentaries + stories
    }

    /// The three on show first, then other threes out of the same fifteen, so
    /// "Show three others" never turns into an endless list.
    var tonightPages: [[PickVideo]] {
        var pages = tonight.isEmpty ? [] : [tonight]
        var rest = all.filter { video in !tonight.contains { $0.id == video.id } }
        while rest.count >= 3 {
            var page: [PickVideo] = []
            for length in PickLength.allCases {
                if let index = rest.firstIndex(where: { PickLength(seconds: $0.seconds ?? 0) == length }) {
                    page.append(rest.remove(at: index))
                }
            }
            while page.count < 3 { page.append(rest.removeFirst()) }
            pages.append(page.sorted { ($0.seconds ?? 0) < ($1.seconds ?? 0) })
        }
        return pages
    }

    /// Takes a video off the page. One of the three for tonight is replaced by
    /// another of today's that takes about as long.
    mutating func remove(_ id: String) {
        makeYourOwn.removeAll { $0.id == id }
        documentaries.removeAll { $0.id == id }
        stories.removeAll { $0.id == id }
        if feature?.id == id { feature = nil }
        guard let index = tonight.firstIndex(where: { $0.id == id }) else { return }
        let length = PickLength(seconds: tonight[index].seconds ?? 0)
        tonight.remove(at: index)
        let rest = documentaries + stories + makeYourOwn
        guard let next = rest.first(where: { PickLength(seconds: $0.seconds ?? 0) == length }) ?? rest.first else { return }
        remove(next.id)
        tonight.insert(next, at: index)
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let morning = calendar.date(byAdding: .hour, value: -5, to: date) ?? date
        let parts = calendar.dateComponents([.year, .month, .day], from: morning)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// Everything Picks keeps for one Profile, on this iPad only.
public struct PicksState: Codable, Equatable, Sendable {
    public var amounts: [String: PickAmount]
    public var removedChannelIDs: [String]
    public var addedChannels: [PickChannel]
    /// Newest first.
    public var events: [PickEvent]
    /// Videos saved from Picks, newest first. The Library's "Videos".
    public var saved: [SavedPick]
    /// Videos the viewer loves, newest first.
    public var loved: [SavedPick]
    /// Every video that was played, the latest first. Unlike `events` this is
    /// for the viewer to look back at, not to learn from.
    public var watched: [WatchedPick]
    /// Where unfinished videos stopped, in seconds.
    public var positions: [String: Int]
    /// Videos already shown, oldest first, so that they do not come back.
    public var shownIDs: [String]
    public var edition: PicksEdition?

    static let eventLimit = 300
    static let shownLimit = 1_500
    static let positionLimit = 100
    static let watchedLimit = 1_000

    public init() {
        amounts = [:]
        removedChannelIDs = []
        addedChannels = []
        events = []
        saved = []
        loved = []
        watched = []
        positions = [:]
        shownIDs = []
        edition = nil
    }

    private enum CodingKeys: String, CodingKey {
        case amounts, removedChannelIDs, addedChannels, events, saved, loved, watched, positions, shownIDs, edition
    }

    /// Every part decodes on its own: a value this version cannot read costs
    /// only itself.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        amounts = (try? container.decodeIfPresent([String: PickAmount].self, forKey: .amounts)) ?? [:]
        removedChannelIDs = (try? container.decodeIfPresent([String].self, forKey: .removedChannelIDs)) ?? []
        addedChannels = (try? container.decodeIfPresent([PickChannel].self, forKey: .addedChannels)) ?? []
        events = (try? container.decodeIfPresent([PickEvent].self, forKey: .events)) ?? []
        saved = (try? container.decodeIfPresent([SavedPick].self, forKey: .saved)) ?? []
        loved = (try? container.decodeIfPresent([SavedPick].self, forKey: .loved)) ?? []
        // Before there was a list, only the events told what was played.
        watched = (try? container.decodeIfPresent([WatchedPick].self, forKey: .watched))
            ?? events.filter { $0.kind == .finished || $0.kind == .stopped }
                .map { WatchedPick(video: $0.video, date: $0.date, isFinished: $0.kind == .finished) }
        positions = (try? container.decodeIfPresent([String: Int].self, forKey: .positions)) ?? [:]
        shownIDs = (try? container.decodeIfPresent([String].self, forKey: .shownIDs)) ?? []
        edition = (try? container.decodeIfPresent(PicksEdition.self, forKey: .edition)) ?? nil
    }

    func amount(of theme: PickTheme) -> PickAmount {
        amounts[theme.rawValue] ?? .some
    }

    /// The channels on the Tune page: the starters minus the removed ones,
    /// plus the viewer's own.
    var channels: [PickChannel] {
        let removed = Set(removedChannelIDs)
        let added = addedChannels.filter { !removed.contains($0.id) }
        let addedIDs = Set(added.map(\.id))
        return PickChannels.starters.filter { !removed.contains($0.id) && !addedIDs.contains($0.id) } + added
    }

    func isSaved(_ videoID: String) -> Bool {
        saved.contains { $0.id == videoID }
    }

    func isLoved(_ videoID: String) -> Bool {
        loved.contains { $0.id == videoID }
    }

    func isNotForMe(_ videoID: String) -> Bool {
        events.contains { $0.kind == .notForMe && $0.video.id == videoID }
    }

    // MARK: - Changes

    /// Keeps one event per video and kind; finishing replaces having stopped.
    mutating func record(_ kind: PickEvent.Kind, _ video: PickVideo, secondsWatched: Int? = nil, now: Date) {
        events.removeAll {
            $0.video.id == video.id
                && ($0.kind == kind || (kind == .finished && $0.kind == .stopped))
        }
        events.insert(PickEvent(kind: kind, video: video, date: now, secondsWatched: secondsWatched), at: 0)
        if events.count > Self.eventLimit { events.removeLast(events.count - Self.eventLimit) }
        if kind == .finished || kind == .stopped {
            watched.removeAll { $0.id == video.id }
            watched.insert(WatchedPick(video: video, date: now, isFinished: kind == .finished), at: 0)
            if watched.count > Self.watchedLimit { watched.removeLast(watched.count - Self.watchedLimit) }
        }
    }

    /// Loving a video and "Not for me" rule each other out.
    mutating func setLoved(_ isLoved: Bool, _ video: PickVideo, now: Date) {
        loved.removeAll { $0.id == video.id }
        events.removeAll { $0.video.id == video.id && ($0.kind == .loved || (isLoved && $0.kind == .notForMe)) }
        guard isLoved else { return }
        loved.insert(SavedPick(video: video, date: now), at: 0)
        record(.loved, video, now: now)
    }

    mutating func setNotForMe(_ isNotForMe: Bool, _ video: PickVideo, now: Date) {
        guard isNotForMe else {
            events.removeAll { $0.kind == .notForMe && $0.video.id == video.id }
            return
        }
        setLoved(false, video, now: now)
        record(.notForMe, video, now: now)
        edition?.remove(video.id)
    }

    /// Takes a video off the Watched list and forgets that it was played.
    mutating func removeWatched(_ videoID: String) {
        watched.removeAll { $0.id == videoID }
        events.removeAll { $0.video.id == videoID && ($0.kind == .finished || $0.kind == .stopped) }
        positions[videoID] = nil
    }

    mutating func setSaved(_ isSaved: Bool, _ video: PickVideo, now: Date) {
        saved.removeAll { $0.id == video.id }
        events.removeAll { $0.kind == .saved && $0.video.id == video.id }
        guard isSaved else { return }
        saved.insert(SavedPick(video: video, date: now), at: 0)
        record(.saved, video, now: now)
    }

    /// Forgets one line of "What Vesper knows". A saved or loved video itself
    /// stays.
    mutating func forget(_ event: PickEvent) {
        if event.kind == .finished || event.kind == .stopped { removeWatched(event.video.id) }
        events.removeAll { $0.id == event.id }
        if event.kind == .stopped { positions[event.video.id] = nil }
    }

    /// Forgets everything learned. What the viewer set, saved or loves stays
    /// theirs.
    mutating func eraseLearned() {
        events = []
        watched = []
        positions = [:]
        shownIDs = []
    }

    /// Keeps where a video is and that it was started, so that it also shows in
    /// "Continue Watching" when the app is closed in the middle of it.
    mutating func keepPlace(_ seconds: Int, of video: PickVideo, now: Date) {
        setPosition(seconds, for: video.id)
        // Watched once already: it stays finished, and is the latest again.
        record(isFinished(video.id) ? .finished : .stopped, video, secondsWatched: seconds, now: now)
    }

    mutating func setPosition(_ seconds: Int?, for videoID: String) {
        positions[videoID] = seconds
        if positions.count > Self.positionLimit, let extra = positions.keys.first(where: { $0 != videoID }) {
            positions[extra] = nil
        }
    }

    /// The Tune page's order: the viewer's own channels first, then one of
    /// every theme in turn, so that the first dozen show the whole mix.
    var channelsByMix: [PickChannel] {
        let added = Set(addedChannels.map(\.id))
        let starters = channels.filter { !added.contains($0.id) }
        var turns: [String: Int] = [:]
        let ordered = starters.map { channel -> (Int, PickChannel) in
            let turn = turns[channel.theme.rawValue, default: 0]
            turns[channel.theme.rawValue] = turn + 1
            return (turn, channel)
        }
        return channels.filter { added.contains($0.id) }.reversed()
            + ordered.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
    }

    mutating func removeChannel(_ id: String) {
        addedChannels.removeAll { $0.id == id }
        if !removedChannelIDs.contains(id) { removedChannelIDs.append(id) }
    }

    mutating func addChannel(_ channel: PickChannel) {
        removedChannelIDs.removeAll { $0 == channel.id }
        guard !PickChannels.starters.contains(where: { $0.id == channel.id }) else { return }
        addedChannels.removeAll { $0.id == channel.id }
        addedChannels.append(channel)
    }

    mutating func show(_ edition: PicksEdition) {
        self.edition = edition
        let fresh = edition.all.map(\.id)
        shownIDs.removeAll { fresh.contains($0) }
        shownIDs.append(contentsOf: fresh)
        if shownIDs.count > Self.shownLimit { shownIDs.removeFirst(shownIDs.count - Self.shownLimit) }
    }
}
