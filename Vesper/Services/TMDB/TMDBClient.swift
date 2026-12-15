import Foundation

/// Canonical TMDB metadata spine client (ADR-0003). The API key is provided
/// dynamically so Settings changes take effect without rebuilding the client.
public struct TMDBClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.themoviedb.org/3")!

    public let session: URLSession
    public let baseURL: URL
    public let language: String
    private let apiKeyProvider: @Sendable () -> String?

    public init(
        session: URLSession = .shared,
        baseURL: URL = TMDBClient.defaultBaseURL,
        language: String = "en-US",
        apiKeyProvider: @escaping @Sendable () -> String?
    ) {
        self.session = session
        self.baseURL = baseURL
        self.language = language
        self.apiKeyProvider = apiKeyProvider
    }

    public init(
        session: URLSession = .shared,
        baseURL: URL = TMDBClient.defaultBaseURL,
        language: String = "en-US",
        apiKey: String
    ) {
        self.init(
            session: session,
            baseURL: baseURL,
            language: language,
            apiKeyProvider: { apiKey }
        )
    }

    // MARK: - Catalog lists

    public func trending(kind: TitleKind? = nil, page: Int = 1) async throws -> [Title] {
        let segment: String
        switch kind {
        case .movie: segment = "movie"
        case .series: segment = "tv"
        case nil: segment = "all"
        }
        let json = try await request(
            path: "trending/\(segment)/week",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { Self.title(from: $0, defaultKind: kind) }
    }

    public func popular(kind: TitleKind, page: Int = 1) async throws -> [Title] {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/popular",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { Self.title(from: $0, defaultKind: kind) }
    }

    public func topRated(kind: TitleKind, page: Int = 1) async throws -> [Title] {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/top_rated",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { Self.title(from: $0, defaultKind: kind) }
    }

    public func search(query: String, page: Int = 1) async throws -> [Title] {
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if items[0].value == "" {
            items[0].value = " "
        }
        let json = try await request(path: "search/multi", queryItems: items)
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { item -> Title? in
            guard let mediaType = item["media_type"] as? String else { return nil }
            switch mediaType {
            case "movie":
                return Self.title(from: item, defaultKind: .movie)
            case "tv":
                return Self.title(from: item, defaultKind: .series)
            default:
                return nil
            }
        }
    }

    // MARK: - Details, episodes, external IDs

    public func titleDetails(tmdbID: Int, kind: TitleKind) async throws -> TitleDetails {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/\(tmdbID)",
            queryItems: [
                URLQueryItem(
                    name: "append_to_response",
                    value: "external_ids,credits,videos,images"
                )
            ]
        )

        let externalDict = json["external_ids"] as? [String: Any]
        let imdbID = Self.nonEmptyString(externalDict?["imdb_id"])
            ?? Self.nonEmptyString(json["imdb_id"])

        guard var title = Self.title(from: json, defaultKind: kind, explicitIMDbID: imdbID) else {
            throw TMDBError.invalidResponse
        }

        let cast = Self.castMembers(from: json["credits"])
        let logoPath = Self.bestLogoPath(from: json["images"])
        let trailerKey = Self.bestTrailerKey(from: json["videos"])
        let seasons = Self.seasonSummaries(from: json["seasons"])

        title.logoPath = logoPath
        title.trailerYouTubeKey = trailerKey

        return TitleDetails(
            title: title,
            cast: cast,
            logoPath: logoPath,
            trailerYouTubeKey: trailerKey,
            seasons: seasons
        )
    }

    public func seasonEpisodes(tmdbID: Int, seasonNumber: Int) async throws -> [Episode] {
        let json = try await request(
            path: "tv/\(tmdbID)/season/\(seasonNumber)",
            queryItems: []
        )
        let episodes = Self.dictionaryArray(json["episodes"])
        let titleID = "tmdb:\(tmdbID)"
        return episodes.compactMap { item -> Episode? in
            guard let episodeNumber = Self.int(item["episode_number"]) else { return nil }
            let name = Self.nonEmptyString(item["name"]) ?? "Episode \(episodeNumber)"
            return Episode(
                titleID: titleID,
                seasonNumber: Self.int(item["season_number"]) ?? seasonNumber,
                episodeNumber: episodeNumber,
                name: name,
                overview: Self.string(item["overview"]) ?? "",
                stillPath: Self.nonEmptyString(item["still_path"]),
                airDate: Self.nonEmptyString(item["air_date"]),
                runtimeMinutes: Self.int(item["runtime"]),
                rating: Self.double(item["vote_average"])
            )
        }
        .sorted { $0.episodeNumber < $1.episodeNumber }
    }

    /// Resolves an IMDb ID (typically from a Stremio Catalog entry) to the
    /// canonical TMDB-anchored Title.
    public func resolveExternalID(imdbID: String) async throws -> Title? {
        let json = try await request(
            path: "find/\(imdbID)",
            queryItems: [URLQueryItem(name: "external_source", value: "imdb_id")]
        )
        if let movie = Self.dictionaryArray(json["movie_results"]).first,
           let title = Self.title(from: movie, defaultKind: .movie, explicitIMDbID: imdbID) {
            return title
        }
        if let tv = Self.dictionaryArray(json["tv_results"]).first,
           let title = Self.title(from: tv, defaultKind: .series, explicitIMDbID: imdbID) {
            return title
        }
        return nil
    }

    // MARK: - Networking

    private func request(
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> [String: Any] {
        guard let apiKey = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty else {
            throw TMDBError.missingAPIKey
        }

        let trimmedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: "\(trimmedBase)/\(trimmedPath)") else {
            throw TMDBError.invalidURL
        }

        var items = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "language", value: language)
        ]
        items.append(contentsOf: queryItems)
        components.queryItems = items

        guard let url = components.url else {
            throw TMDBError.invalidURL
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
            throw TMDBError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw TMDBError.httpStatus(http.statusCode)
        }

        let decoded: Any
        do {
            decoded = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw TMDBError.decodingFailed("Invalid JSON")
        }
        guard let dictionary = decoded as? [String: Any] else {
            throw TMDBError.invalidResponse
        }
        return dictionary
    }

    // MARK: - Mapping

    private static func pathSegment(for kind: TitleKind) -> String {
        kind == .movie ? "movie" : "tv"
    }

    private static func title(
        from dict: [String: Any],
        defaultKind: TitleKind?,
        explicitIMDbID: String? = nil
    ) -> Title? {
        guard let tmdbID = int(dict["id"]) else { return nil }

        let kind: TitleKind
        if let mediaType = dict["media_type"] as? String {
            if mediaType == "movie" {
                kind = .movie
            } else if mediaType == "tv" {
                kind = .series
            } else if let defaultKind {
                kind = defaultKind
            } else {
                return nil
            }
        } else if let defaultKind {
            kind = defaultKind
        } else {
            return nil
        }

        let name = nonEmptyString(dict["title"])
            ?? nonEmptyString(dict["name"])
            ?? nonEmptyString(dict["original_title"])
            ?? nonEmptyString(dict["original_name"])
            ?? "Untitled"

        let releaseDate = nonEmptyString(dict["release_date"])
            ?? nonEmptyString(dict["first_air_date"])

        let genres: [String]
        if let genreDicts = dict["genres"] as? [[String: Any]] {
            genres = genreDicts.compactMap { nonEmptyString($0["name"]) }
        } else if let genreNames = dict["genres"] as? [String] {
            genres = genreNames
        } else {
            genres = []
        }

        var runtime = int(dict["runtime"])
        if runtime == nil, let runtimes = dict["episode_run_time"] as? [Any] {
            runtime = runtimes.compactMap { int($0) }.first
        }

        let externalDict = dict["external_ids"] as? [String: Any]
        let imdbID = explicitIMDbID
            ?? nonEmptyString(externalDict?["imdb_id"])
            ?? nonEmptyString(dict["imdb_id"])

        return Title(
            tmdbID: tmdbID,
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: name,
            kind: kind,
            overview: string(dict["overview"]) ?? "",
            posterPath: nonEmptyString(dict["poster_path"]),
            backdropPath: nonEmptyString(dict["backdrop_path"]),
            releaseDate: releaseDate,
            genres: genres,
            runtimeMinutes: runtime,
            rating: double(dict["vote_average"]),
            numberOfSeasons: int(dict["number_of_seasons"])
        )
    }

    private static func castMembers(from value: Any?) -> [CastMember] {
        guard let credits = value as? [String: Any] else { return [] }
        let cast = dictionaryArray(credits["cast"])
        return cast.compactMap { member -> CastMember? in
            guard let name = nonEmptyString(member["name"]) else { return nil }
            return CastMember(
                id: int(member["id"]) ?? 0,
                name: name,
                character: nonEmptyString(member["character"]),
                profilePath: nonEmptyString(member["profile_path"]),
                order: int(member["order"]) ?? int(member["cast_id"])
            )
        }
        .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
    }

    private static func bestLogoPath(from value: Any?) -> String? {
        guard let images = value as? [String: Any] else { return nil }
        let logos = dictionaryArray(images["logos"])
        guard !logos.isEmpty else { return nil }

        func score(_ logo: [String: Any]) -> Int {
            let language = (logo["iso_639_1"] as? String)?.lowercased()
            var score = 0
            if language == "en" { score += 100 }
            else if language == nil || language == "xx" { score += 60 }
            if let width = int(logo["width"]), let height = int(logo["height"]), height > 0 {
                score += min(40, width / max(1, height) * 10)
            }
            if double(logo["vote_average"]) ?? 0 > 5 { score += 10 }
            return score
        }

        let sorted = logos.enumerated().sorted { lhs, rhs in
            let ls = score(lhs.element)
            let rs = score(rhs.element)
            if ls != rs { return ls > rs }
            return lhs.offset < rhs.offset
        }
        return sorted.lazy.compactMap { nonEmptyString($0.element["file_path"]) }.first
    }

    private static func bestTrailerKey(from value: Any?) -> String? {
        guard let videos = value as? [String: Any] else { return nil }
        let results = dictionaryArray(videos["results"]).filter { video in
            let site = (video["site"] as? String)?.lowercased()
            return site == "youtube" && nonEmptyString(video["key"]) != nil
        }
        guard !results.isEmpty else { return nil }

        let trailers = results.filter {
            (($0["type"] as? String)?.lowercased()) == "trailer"
        }
        let teasers = results.filter {
            (($0["type"] as? String)?.lowercased()) == "teaser"
        }
        let preferred = trailers.first(where: { ($0["official"] as? Bool) == true })
            ?? trailers.first
            ?? teasers.first
            ?? results.first
        return preferred.flatMap { nonEmptyString($0["key"]) }
    }

    private static func seasonSummaries(from value: Any?) -> [SeasonSummary] {
        let seasons = dictionaryArray(value)
        return seasons.compactMap { season -> SeasonSummary? in
            guard let number = int(season["season_number"]) else { return nil }
            return SeasonSummary(
                seasonNumber: number,
                name: nonEmptyString(season["name"]) ?? "Season \(number)",
                overview: string(season["overview"]) ?? "",
                posterPath: nonEmptyString(season["poster_path"]),
                airDate: nonEmptyString(season["air_date"]),
                episodeCount: int(season["episode_count"])
            )
        }
        .sorted { $0.seasonNumber < $1.seasonNumber }
    }

    // MARK: - JSON helpers

    private static func dictionaryArray(_ value: Any?) -> [[String: Any]] {
        (value as? [[String: Any]]) ?? []
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func string(_ value: Any?) -> String? {
        value as? String
    }

    private static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}
