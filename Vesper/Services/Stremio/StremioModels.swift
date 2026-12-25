import Foundation

public enum StremioError: Error, LocalizedError, Equatable {
    case invalidManifestURL
    case invalidResourceURL
    case httpStatus(Int)
    case invalidResponse
    case timeout

    public var errorDescription: String? {
        switch self {
        case .invalidManifestURL:
            return "Could not resolve the Addon manifest URL."
        case .invalidResourceURL:
            return "Could not build an Addon resource URL."
        case .httpStatus(let code):
            return "Addon request failed with HTTP status \(code)."
        case .invalidResponse:
            return "Addon returned an unexpected response."
        case .timeout:
            return "Addon request timed out."
        }
    }
}

/// A catalog entry returned by a Stremio Addon.
public struct StremioMetaPreview: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var type: String?
    public var name: String
    public var poster: URL?
    public var background: URL?
    public var logo: URL?
    public var description: String?
    public var releaseInfo: String?
    public var imdbRating: Double?
    public var genres: [String]
    /// Top-billed cast and directors, when the catalog includes them.
    public var people: [String]?

    public init(
        id: String,
        type: String? = nil,
        name: String,
        poster: URL? = nil,
        background: URL? = nil,
        logo: URL? = nil,
        description: String? = nil,
        releaseInfo: String? = nil,
        imdbRating: Double? = nil,
        genres: [String] = [],
        people: [String]? = nil
    ) {
        self.people = people
        self.id = id
        self.type = type
        self.name = name
        self.poster = poster
        self.background = background
        self.logo = logo
        self.description = description
        self.releaseInfo = releaseInfo
        self.imdbRating = imdbRating
        self.genres = genres
    }
}

public struct StremioVideo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String?
    public var season: Int?
    public var episode: Int?
    public var overview: String?
    public var thumbnail: URL?
    public var released: String?

    public init(
        id: String,
        title: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        overview: String? = nil,
        thumbnail: URL? = nil,
        released: String? = nil
    ) {
        self.id = id
        self.title = title
        self.season = season
        self.episode = episode
        self.overview = overview
        self.thumbnail = thumbnail
        self.released = released
    }
}

/// Detailed metadata returned by a Stremio Addon's `meta` resource.
public struct StremioMeta: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var type: String?
    public var name: String
    public var poster: URL?
    public var background: URL?
    public var logo: URL?
    public var description: String?
    public var releaseInfo: String?
    public var imdbRating: Double?
    public var genres: [String]
    public var runtime: String?
    public var cast: [String]
    public var director: [String]
    public var videos: [StremioVideo]
    public var writer: [String]?
    public var country: String?
    public var language: String?

    public init(
        id: String,
        type: String? = nil,
        name: String,
        poster: URL? = nil,
        background: URL? = nil,
        logo: URL? = nil,
        description: String? = nil,
        releaseInfo: String? = nil,
        imdbRating: Double? = nil,
        genres: [String] = [],
        runtime: String? = nil,
        cast: [String] = [],
        director: [String] = [],
        videos: [StremioVideo] = [],
        writer: [String]? = nil,
        country: String? = nil,
        language: String? = nil
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.poster = poster
        self.background = background
        self.logo = logo
        self.description = description
        self.releaseInfo = releaseInfo
        self.imdbRating = imdbRating
        self.genres = genres
        self.runtime = runtime
        self.cast = cast
        self.director = director
        self.videos = videos
        self.writer = writer
        self.country = country
        self.language = language
    }
}
