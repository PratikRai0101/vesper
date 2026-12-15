import Foundation

/// AniSkip v2 client for anime opening, ending, and recap skip times.
public struct AniSkipClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.aniskip.com")!

    public let session: URLSession
    public let baseURL: URL

    public init(
        session: URLSession = .shared,
        baseURL: URL = AniSkipClient.defaultBaseURL
    ) {
        self.session = session
        self.baseURL = baseURL
    }

    /// Fetches skip times for a MAL anime ID and episode number.
    /// `episodeLength` is in seconds (pass a negative value or nil for unknown).
    public func fetchSkipTimes(
        malID: Int,
        episodeNumber: Int,
        episodeLength: TimeInterval? = nil,
        targetID: String? = nil
    ) async throws -> [SkipSegment] {
        let trimmedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(
            string: "\(trimmedBase)/v2/skip-times/\(malID)/\(episodeNumber)"
        ) else {
            throw SkipSegmentsError.invalidURL
        }
        let length = max(0, episodeLength ?? 0)
        let lengthString = String(Int(length.rounded()))
        components.queryItems = [
            URLQueryItem(name: "types[]", value: "op"),
            URLQueryItem(name: "types[]", value: "ed"),
            URLQueryItem(name: "types[]", value: "recap"),
            URLQueryItem(name: "episodeLength", value: lengthString)
        ]
        guard let url = components.url else {
            throw SkipSegmentsError.invalidURL
        }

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
        if let found = dictionary["found"] as? Bool, !found {
            return []
        }
        guard let results = dictionary["results"] as? [[String: Any]] else {
            return []
        }

        let segments = results.compactMap { result -> SkipSegment? in
            guard let skipType = (result["skipType"] as? String)?.lowercased(),
                  let interval = result["interval"] as? [String: Any],
                  let start = Self.double(interval["startTime"]),
                  let end = Self.double(interval["endTime"]) else {
                return nil
            }
            let kind: SkipSegmentKind
            switch skipType {
            case "op", "mixed-op":
                kind = .intro
            case "ed", "mixed-ed":
                kind = .outro
            case "recap":
                kind = .recap
            default:
                return nil
            }
            let segment = SkipSegment(
                kind: kind,
                startTime: start,
                endTime: end,
                source: "AniSkip",
                targetID: targetID
            )
            return segment.isValid ? segment : nil
        }
        return segments.sorted { $0.startTime < $1.startTime }
    }

    /// Alias matching the terminology used by `SkipSegmentResolver`.
    public func fetchSegments(
        malID: Int,
        episodeNumber: Int,
        episodeLength: TimeInterval? = nil,
        targetID: String? = nil
    ) async throws -> [SkipSegment] {
        try await fetchSkipTimes(
            malID: malID,
            episodeNumber: episodeNumber,
            episodeLength: episodeLength,
            targetID: targetID
        )
    }

    private static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}
