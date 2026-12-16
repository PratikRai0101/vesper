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

    public init(
        title: Title,
        cast: [CastMember] = [],
        logoPath: String? = nil,
        trailerYouTubeKey: String? = nil,
        seasons: [SeasonSummary] = []
    ) {
        self.title = title
        self.cast = cast
        self.logoPath = logoPath
        self.trailerYouTubeKey = trailerYouTubeKey
        self.seasons = seasons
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
        imageURL(path, size: size)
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
