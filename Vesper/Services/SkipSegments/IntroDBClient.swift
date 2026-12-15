import Foundation

/// IntroDB client for TV episode and movie intro, recap, and outro timestamps.
/// Reads need no API key.
public struct IntroDBClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.introdb.app")!

    public let session: URLSession
    public let baseURL: URL

    public init(
        session: URLSession = .shared,
        baseURL: URL = IntroDBClient.defaultBaseURL
    ) {
        self.session = session
        self.baseURL = baseURL
    }

    /// Fetches Skip Segments for a TV episode (`season` + `episode`) or a
    /// movie (both nil, using `is_movie=true`). Returns `[]` on 404/no data.
    public func fetchSegments(
        imdbID: String,
        season: Int?,
        episode: Int?,
        targetID: String? = nil
    ) async throws -> [SkipSegment] {
        let trimmedID = imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return [] }

        var queryItems = [URLQueryItem(name: "imdb_id", value: trimmedID)]
        if let season, let episode {
            queryItems.append(URLQueryItem(name: "season", value: String(season)))
            queryItems.append(URLQueryItem(name: "episode", value: String(episode)))
        } else if season == nil && episode == nil {
            queryItems.append(URLQueryItem(name: "is_movie", value: "true"))
        } else {
            return []
        }

        let url = try makeURL(path: "segments", queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            throw SkipSegmentsError.invalidResponse
        }
        if http.statusCode == 404 {
            return []
        }
        guard (200...299).contains(http.statusCode) else {
            throw SkipSegmentsError.httpStatus(http.statusCode)
        }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SkipSegmentsError.invalidResponse
        }
        guard let dictionary = root as? [String: Any] else {
            throw SkipSegmentsError.invalidResponse
        }

        var segments: [SkipSegment] = []
        let mapping: [(key: String, kind: SkipSegmentKind)] = [
            ("intro", .intro),
            ("recap", .recap),
            ("outro", .outro)
        ]
        for entry in mapping {
            guard let raw = dictionary[entry.key] as? [String: Any] else { continue }
            guard let start = Self.timeInterval(from: raw, secondsKey: "start_sec", millisecondsKey: "start_ms"),
                  let end = Self.timeInterval(from: raw, secondsKey: "end_sec", millisecondsKey: "end_ms") else {
                continue
            }
            let segment = SkipSegment(
                kind: entry.kind,
                startTime: start,
                endTime: end,
                source: "IntroDB",
                targetID: targetID,
                confidence: Self.double(raw["confidence"])
            )
            if segment.isValid {
                segments.append(segment)
            }
        }
        return segments.sorted { $0.startTime < $1.startTime }
    }

    public func fetchSegments(for title: Title, episode: Episode?) async throws -> [SkipSegment] {
        guard let imdbID = title.imdbID, !imdbID.isEmpty else { return [] }
        switch title.kind {
        case .movie:
            return try await fetchSegments(
                imdbID: imdbID,
                season: nil,
                episode: nil,
                targetID: title.id
            )
        case .series:
            guard let episode else { return [] }
            return try await fetchSegments(
                imdbID: imdbID,
                season: episode.seasonNumber,
                episode: episode.episodeNumber,
                targetID: episode.id
            )
        }
    }

    private func makeURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        let trimmedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: "\(trimmedBase)/\(trimmedPath)") else {
            throw SkipSegmentsError.invalidURL
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw SkipSegmentsError.invalidURL
        }
        return url
    }

    private static func timeInterval(
        from dictionary: [String: Any],
        secondsKey: String,
        millisecondsKey: String
    ) -> TimeInterval? {
        if let milliseconds = double(dictionary[millisecondsKey]) {
            return milliseconds / 1000.0
        }
        if let seconds = double(dictionary[secondsKey]) {
            return seconds
        }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}
