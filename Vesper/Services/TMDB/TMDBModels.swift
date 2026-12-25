import Foundation

public enum TMDBError: Error, LocalizedError, Equatable {
    case missingAPIKey
    case invalidURL
    case httpStatus(Int)
    case invalidResponse
    case decodingFailed(String)
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "A TMDB API key is required. Add one in Settings."
        case .invalidURL:
            return "Could not build a valid TMDB request URL."
        case .httpStatus(let status):
            return "TMDB request failed with HTTP status \(status)."
        case .invalidResponse:
            return "TMDB returned an unexpected response."
        case .decodingFailed(let message):
            return "Could not decode TMDB response: \(message)"
        case .unreachable(let message):
            return "Could not reach TMDB: \(message)"
        }
    }
}

public struct CastMember: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var character: String?
    public var profilePath: String?
    public var order: Int?

    public init(
        id: Int,
        name: String,
        character: String? = nil,
        profilePath: String? = nil,
        order: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.character = character
        self.profilePath = profilePath
        self.order = order
    }
}

/// A person in a Title's credits (director, writer, creator, or company).
public struct CreditPerson: Codable, Sendable, Hashable, Identifiable {
    public var id: Int?
    public var name: String

    public init(id: Int? = nil, name: String) {
        self.id = id
        self.name = name
    }
}

/// A trailer or other video attached to a Title.
public struct TitleVideo: Codable, Sendable, Hashable {
    public var key: String
    public var name: String?
    public var site: String
    public var type: String
    public var official: Bool
    public var publishedAt: String?

    public init(
        key: String,
        name: String? = nil,
        site: String,
        type: String,
        official: Bool = false,
        publishedAt: String? = nil
    ) {
        self.key = key
        self.name = name
        self.site = site
        self.type = type
        self.official = official
        self.publishedAt = publishedAt
    }
}

/// The TMDB collection a film belongs to.
public struct TitleCollection: Codable, Sendable, Hashable {
    public var id: Int
    public var name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

public struct SeasonSummary: Codable, Sendable, Hashable, Identifiable {
    public var seasonNumber: Int
    public var name: String
    public var overview: String
    public var posterPath: String?
    public var airDate: String?
    public var episodeCount: Int?

    public var id: Int { seasonNumber }

    public init(
        seasonNumber: Int,
        name: String,
        overview: String = "",
        posterPath: String? = nil,
        airDate: String? = nil,
        episodeCount: Int? = nil
    ) {
        self.seasonNumber = seasonNumber
        self.name = name
        self.overview = overview
        self.posterPath = posterPath
        self.airDate = airDate
        self.episodeCount = episodeCount
    }
}

/// Enriched canonical Title metadata returned by `TMDBClient.titleDetails`.
public struct TitleDetails: Codable, Sendable, Hashable {
    public var title: Title
    public var cast: [CastMember]
    public var logoPath: String?
    public var trailerYouTubeKey: String?
    public var seasons: [SeasonSummary]
    /// Credits shown under "Who made it". New fields are optional/empty so
    /// older cached data still decodes.
    public var directors: [CreditPerson]
    public var writers: [CreditPerson]
    public var videos: [TitleVideo]
    public var collection: TitleCollection?
    public var productionCompanies: [CreditPerson]
    public var countries: [String]
    public var languages: [String]
    public var lastAirDate: String?

    public init(
        title: Title,
        cast: [CastMember] = [],
        logoPath: String? = nil,
        trailerYouTubeKey: String? = nil,
        seasons: [SeasonSummary] = [],
        directors: [CreditPerson] = [],
        writers: [CreditPerson] = [],
        videos: [TitleVideo] = [],
        collection: TitleCollection? = nil,
        productionCompanies: [CreditPerson] = [],
        countries: [String] = [],
        languages: [String] = [],
        lastAirDate: String? = nil
    ) {
        self.title = title
        self.cast = cast
        self.logoPath = logoPath
        self.trailerYouTubeKey = trailerYouTubeKey
        self.seasons = seasons
        self.directors = directors
        self.writers = writers
        self.videos = videos
        self.collection = collection
        self.productionCompanies = productionCompanies
        self.countries = countries
        self.languages = languages
        self.lastAirDate = lastAirDate
    }

    private enum CodingKeys: String, CodingKey {
        case title, cast, logoPath, trailerYouTubeKey, seasons
        case directors, writers, videos, collection, productionCompanies
        case countries, languages, lastAirDate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(Title.self, forKey: .title)
        cast = try container.decodeIfPresent([CastMember].self, forKey: .cast) ?? []
        logoPath = try container.decodeIfPresent(String.self, forKey: .logoPath)
        trailerYouTubeKey = try container.decodeIfPresent(String.self, forKey: .trailerYouTubeKey)
        seasons = try container.decodeIfPresent([SeasonSummary].self, forKey: .seasons) ?? []
        directors = try container.decodeIfPresent([CreditPerson].self, forKey: .directors) ?? []
        writers = try container.decodeIfPresent([CreditPerson].self, forKey: .writers) ?? []
        videos = try container.decodeIfPresent([TitleVideo].self, forKey: .videos) ?? []
        collection = try container.decodeIfPresent(TitleCollection.self, forKey: .collection)
        productionCompanies = try container.decodeIfPresent([CreditPerson].self, forKey: .productionCompanies) ?? []
        countries = try container.decodeIfPresent([String].self, forKey: .countries) ?? []
        languages = try container.decodeIfPresent([String].self, forKey: .languages) ?? []
        lastAirDate = try container.decodeIfPresent(String.self, forKey: .lastAirDate)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(cast, forKey: .cast)
        try container.encodeIfPresent(logoPath, forKey: .logoPath)
        try container.encodeIfPresent(trailerYouTubeKey, forKey: .trailerYouTubeKey)
        try container.encode(seasons, forKey: .seasons)
        try container.encode(directors, forKey: .directors)
        try container.encode(writers, forKey: .writers)
        try container.encode(videos, forKey: .videos)
        try container.encodeIfPresent(collection, forKey: .collection)
        try container.encode(productionCompanies, forKey: .productionCompanies)
        try container.encode(countries, forKey: .countries)
        try container.encode(languages, forKey: .languages)
        try container.encodeIfPresent(lastAirDate, forKey: .lastAirDate)
    }
}

public enum TMDBImageURL {
    public static let baseURL = URL(string: "https://image.tmdb.org/t/p/")!

    public static func poster(_ path: String?, size: String = "w500") -> URL? {
        imageURL(path, size: size)
    }

    public static func backdrop(_ path: String?, size: String = "w780") -> URL? {
        imageURL(path, size: size)
    }

    public static func still(_ path: String?, size: String = "w300") -> URL? {
        imageURL(path, size: size)
    }

    public static func logo(_ path: String?, size: String = "w500") -> URL? {
        // iPadOS cannot draw an SVG file. TMDB has every SVG logo as PNG too.
        if let path, path.hasPrefix("/"), path.lowercased().hasSuffix(".svg") {
            return imageURL(path.dropLast(3) + "png", size: size)
        }
        return imageURL(path, size: size)
    }

    public static func profile(_ path: String?, size: String = "w185") -> URL? {
        imageURL(path, size: size)
    }

    private static func imageURL(_ path: String?, size: String) -> URL? {
        guard let rawPath = path else { return nil }
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            return URL(string: path)
        }
        let normalizedSize = size.hasSuffix("/") ? String(size.dropLast()) : size
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        return URL(string: baseURL.absoluteString + normalizedSize + normalizedPath)
    }
}
