import Foundation

/// A single numbered installment belonging to a season of a series Title.
public struct Episode: Codable, Sendable, Identifiable, Hashable {
    public var titleID: String
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var name: String
    public var overview: String
    public var stillPath: String?
    public var airDate: String?
    public var runtimeMinutes: Int?
    public var rating: Double?

    /// Stable identifier derived from its series Title and numbering.
    public var id: String { "\(titleID):s\(seasonNumber)e\(episodeNumber)" }

    public init(
        titleID: String,
        seasonNumber: Int,
        episodeNumber: Int,
        name: String,
        overview: String = "",
        stillPath: String? = nil,
        airDate: String? = nil,
        runtimeMinutes: Int? = nil,
        rating: Double? = nil
    ) {
        self.titleID = titleID
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.name = name
        self.overview = overview
        self.stillPath = stillPath
        self.airDate = airDate
        self.runtimeMinutes = runtimeMinutes
        self.rating = rating
    }
}
