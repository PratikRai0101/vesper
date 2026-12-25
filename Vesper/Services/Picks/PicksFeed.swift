import Foundation

/// One video as a channel's public feed lists it.
struct PickFeedEntry: Codable, Hashable, Sendable {
    var id: String
    var title: String
    var published: Date?
    var views: Int
    /// From the channel's most watched videos instead of its newest.
    var isPopular: Bool
}

struct PickChannelFeed: Codable, Hashable, Sendable {
    var entries: [PickFeedEntry]
    var fetchedAt: Date
}

/// Reads YouTube's public channel feeds. No key and no account. The feeds used
/// here list long videos only, so Shorts never arrive.
struct PicksFeedClient: Sendable {
    enum Problem: Error, Equatable {
        case notReachable
        case noSuchChannel
    }

    let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.httpMaximumConnectionsPerHost = 6
            configuration.httpShouldSetCookies = false
            self.session = URLSession(configuration: configuration)
        }
    }

    /// YouTube keeps a playlist of long videos (`UULF`) and one of the most
    /// watched long videos (`UULP`) for every channel.
    static func feedURL(channelID: String, popular: Bool) -> URL? {
        guard isChannelID(channelID) else { return nil }
        let playlist = (popular ? "UULP" : "UULF") + channelID.dropFirst(2)
        return URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=\(playlist)")
    }

    static func isChannelID(_ text: String) -> Bool {
        text.count == 24 && text.hasPrefix("UC")
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Newest and most watched videos of one channel. Fails only when neither
    /// list arrived.
    func feed(channelID: String, now: Date = Date()) async throws -> PickChannelFeed {
        async let newest = try? entries(channelID: channelID, popular: false)
        async let popular = try? entries(channelID: channelID, popular: true)
        let (fresh, best) = await (newest, popular)
        guard fresh != nil || best != nil else { throw Problem.notReachable }
        let known = Set((fresh ?? []).map(\.id))
        return PickChannelFeed(
            entries: (fresh ?? []) + (best ?? []).filter { !known.contains($0.id) },
            fetchedAt: now
        )
    }

    private func entries(channelID: String, popular: Bool) async throws -> [PickFeedEntry] {
        guard let url = Self.feedURL(channelID: channelID, popular: popular) else { throw Problem.noSuchChannel }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem.notReachable }
        return PickFeedParser.entries(in: data, isPopular: popular)
    }

    // MARK: - Lengths

    /// Asks YouTube's embed page, the same page the player loads, how long a
    /// video is. 0 means that it cannot be played here: removed, live or not
    /// allowed outside youtube.com. `nil` means no answer.
    func length(videoID: String) async -> Int? {
        guard let url = URL(string: "https://www.youtube-nocookie.com/embed/\(videoID)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("https://www.youtube-nocookie.com/", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.length(inEmbedPage: String(decoding: data, as: UTF8.self))
    }

    /// The numbers sit in JSON inside a JavaScript string, so the quotes are
    /// escaped.
    static func length(inEmbedPage html: String) -> Int? {
        guard let status = html.range(of: "previewPlayabilityStatus\\\":{") else { return nil }
        let answer = html[status.upperBound...].prefix(200)
        guard answer.contains("\\\"status\\\":\\\"OK\\\""), !answer.contains("\\\"playableInEmbed\\\":false") else { return 0 }
        guard let start = html.range(of: "videoDurationSeconds\\\":\\\"") else { return 0 }
        return Int(html[start.upperBound...].prefix { $0.isNumber }) ?? 0
    }

    /// Several lengths at once. Videos without an answer are missing.
    func lengths(videoIDs: [String], atOnce: Int = 6) async -> [String: Int] {
        await withTaskGroup(of: (String, Int?).self) { group in
            var waiting = videoIDs.makeIterator()
            var result: [String: Int] = [:]
            for _ in 0..<atOnce {
                guard let id = waiting.next() else { break }
                group.addTask { (id, await length(videoID: id)) }
            }
            for await (id, seconds) in group {
                result[id] = seconds
                if !Task.isCancelled, let next = waiting.next() {
                    group.addTask { (next, await length(videoID: next)) }
                }
            }
            return result
        }
    }

    // MARK: - Finding a channel

    /// The page to look at for what the viewer typed: a link, an `@name` or
    /// a name written without spaces.
    static func channelPage(for input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if isChannelID(text) { return URL(string: "https://www.youtube.com/channel/\(text)") }

        if text.contains("/") || text.lowercased().contains("youtu") {
            let full = text.contains("://") ? text : "https://" + text
            guard let link = URLComponents(string: full), let host = link.host?.lowercased(),
                  host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" else { return nil }
            var page = URLComponents()
            page.scheme = "https"
            page.host = host == "youtu.be" ? host : "www.youtube.com"
            page.path = link.path
            page.queryItems = link.queryItems?.filter { $0.name == "v" }
            if page.queryItems?.isEmpty == true { page.queryItems = nil }
            return page.path.count > 1 ? page.url : nil
        }

        let handle = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "@", with: "")
        guard !handle.isEmpty,
              let escaped = handle.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "._-")))
        else { return nil }
        return URL(string: "https://www.youtube.com/@\(escaped)")
    }

    func findChannel(_ input: String) async throws -> PickChannel {
        guard let url = Self.channelPage(for: input) else { throw Problem.noSuchChannel }
        var request = URLRequest(url: url)
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request) else { throw Problem.notReachable }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let found = Self.channel(inPage: String(decoding: data, as: UTF8.self)) else {
            throw Problem.noSuchChannel
        }
        return found
    }

    /// A channel page names its channel in `externalId`, a video page in
    /// `externalChannelId`.
    static func channel(inPage html: String) -> PickChannel? {
        func value(_ pattern: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { return nil }
            return String(html[range])
        }
        let isVideo = html.contains("\"externalChannelId\"")
        guard let id = value("\"externalId\":\"(UC[\\w-]{22})\"") ?? value("\"externalChannelId\":\"(UC[\\w-]{22})\""),
              let name = isVideo
                ? value("\"ownerChannelName\":\"((?:[^\"\\\\]|\\\\.)*)\"")
                : value("<meta property=\"og:title\" content=\"([^\"]*)\"") else { return nil }
        let clean = PickFeedParser.plainText(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return PickChannel(id, clean, .buildingALife)
    }
}

/// Parses YouTube's Atom feed.
final class PickFeedParser: NSObject, XMLParserDelegate {
    private var entries: [PickFeedEntry] = []
    private var current: PickFeedEntry?
    private var text = ""
    private let isPopular: Bool
    private let dates = ISO8601DateFormatter()

    private init(isPopular: Bool) {
        self.isPopular = isPopular
    }

    static func entries(in data: Data, isPopular: Bool) -> [PickFeedEntry] {
        let reader = PickFeedParser(isPopular: isPopular)
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        return reader.entries
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        text = ""
        if name == "entry" {
            current = PickFeedEntry(id: "", title: "", published: nil, views: 0, isPopular: isPopular)
        } else if name == "media:statistics" {
            current?.views = attributes["views"].flatMap(Int.init) ?? 0
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "yt:videoId": current?.id = value
        case "title": current?.title = value
        case "published": current?.published = dates.date(from: value)
        case "entry":
            if let entry = current, !entry.id.isEmpty, !entry.title.isEmpty { entries.append(entry) }
            current = nil
        default: break
        }
        text = ""
    }

    static func plainText(_ text: String) -> String {
        [("&amp;", "&"), ("&#39;", "’"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("\\u0026", "&"), ("\\\"", "\"")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Leaves out emoji and the channel's own name: "A Year Alone | DW
    /// Documentary" would say it twice on a card.
    static func tidyTitle(_ original: String, channelName: String) -> String {
        let plain = String(original.unicodeScalars.filter {
            !($0.properties.isEmojiPresentation || $0.value == 0xFE0F || (0x1F000...0x1FAFF).contains($0.value))
        })
        let title = plain.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        for separator in [" | ", " - ", " – ", " — ", " • "] {
            let parts = title.components(separatedBy: separator)
            if parts.count > 1, let last = parts.last,
               channelName.localizedCaseInsensitiveContains(last) || last.localizedCaseInsensitiveContains(channelName) {
                return parts.dropLast().joined(separator: separator)
            }
        }
        return title
    }
}

/// Feeds and video lengths on disk. They are public and can be fetched again,
/// so iPadOS may clear them.
actor PicksCache {
    private struct Stored: Codable {
        var feeds: [String: PickChannelFeed] = [:]
        /// Seconds by video id; 0 marks a video that cannot be shown here.
        var lengths: [String: Int] = [:]
    }

    static let feedLifetime: TimeInterval = 12 * 60 * 60

    private let url: URL
    private var stored: Stored?

    init(directory: URL? = nil) {
        let folder = directory ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vesper/Picks", isDirectory: true)
        url = folder.appendingPathComponent("feeds.json")
    }

    private func load() -> Stored {
        if let stored { return stored }
        let read = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        stored = read
        return read
    }

    func feeds() -> [String: PickChannelFeed] { load().feeds }
    func lengths() -> [String: Int] { load().lengths }

    func store(feeds: [String: PickChannelFeed]) {
        var value = load()
        value.feeds.merge(feeds) { _, new in new }
        write(value)
    }

    func store(lengths: [String: Int]) {
        guard !lengths.isEmpty else { return }
        var value = load()
        value.lengths.merge(lengths) { _, new in new }
        write(value)
    }

    private func write(_ value: Stored) {
        stored = value
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
