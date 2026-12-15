import Foundation

/// A movie or series anchored to a canonical TMDB identity, with linked
/// external IDs for cross-source lookup.
public enum TitleKind: String, Codable, Sendable, CaseIterable, Hashable {
    case movie
    case series
}

public struct ExternalIDs: Codable, Sendable, Hashable {
    public var imdbID: String?
    public var malID: Int?

    public init(imdbID: String? = nil, malID: Int? = nil) {
        self.imdbID = imdbID
        self.malID = malID
    }
}

public struct Title: Codable, Sendable, Identifiable, Hashable {
    public var tmdbID: Int
    public var externalIDs: ExternalIDs
    public var name: String
    public var kind: TitleKind
    public var overview: String
    public var posterPath: String?
    public var backdropPath: String?
    public var releaseDate: String?
    public var genres: [String]
    public var runtimeMinutes: Int?
    public var rating: Double?
    public var numberOfSeasons: Int?
    public var logoPath: String?
    public var trailerYouTubeKey: String?

    /// Stable canonical identifier used across Watch Progress, Library, and
    /// external-id lookups (e.g. `tmdb:550`).
    public var id: String { "tmdb:\(tmdbID)" }
    public var imdbID: String? { externalIDs.imdbID }
    public var malID: Int? { externalIDs.malID }

    public init(
        tmdbID: Int,
        externalIDs: ExternalIDs = ExternalIDs(),
        name: String,
        kind: TitleKind = .movie,
        overview: String = "",
        posterPath: String? = nil,
        backdropPath: String? = nil,
        releaseDate: String? = nil,
        genres: [String] = [],
        runtimeMinutes: Int? = nil,
        rating: Double? = nil,
        numberOfSeasons: Int? = nil,
        logoPath: String? = nil,
        trailerYouTubeKey: String? = nil
    ) {
        self.tmdbID = tmdbID
        self.externalIDs = externalIDs
        self.name = name
        self.kind = kind
        self.overview = overview
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.releaseDate = releaseDate
        self.genres = genres
        self.runtimeMinutes = runtimeMinutes
        self.rating = rating
        self.numberOfSeasons = numberOfSeasons
        self.logoPath = logoPath
        self.trailerYouTubeKey = trailerYouTubeKey
    }
}
