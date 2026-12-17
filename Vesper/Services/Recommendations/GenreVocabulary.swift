import Foundation

/// Canonical genre names shared by TMDB, Cinemeta, and the recommendation
/// engine. TMDB and IMDb/Cinemeta disagree on a few labels ("Science Fiction"
/// vs "Sci-Fi", "Action & Adventure" vs "Action"), so every feature, affinity,
/// and catalog query funnels through these helpers.
public enum GenreVocabulary {
    private struct Entry {
        let name: String
        let movieID: Int
        let tvID: Int
        let aliases: [String]
    }

    private static let entries: [Entry] = [
        Entry(name: "Action", movieID: 28, tvID: 10759, aliases: ["action & adventure", "action and adventure"]),
        Entry(name: "Adventure", movieID: 12, tvID: 10759, aliases: ["action & adventure", "action and adventure"]),
        Entry(name: "Animation", movieID: 16, tvID: 16, aliases: ["animated"]),
        Entry(name: "Comedy", movieID: 35, tvID: 35, aliases: []),
        Entry(name: "Crime", movieID: 80, tvID: 80, aliases: []),
        Entry(name: "Documentary", movieID: 99, tvID: 99, aliases: []),
        Entry(name: "Drama", movieID: 18, tvID: 18, aliases: []),
        Entry(name: "Family", movieID: 10751, tvID: 10751, aliases: []),
        Entry(name: "Fantasy", movieID: 14, tvID: 10765, aliases: ["sci-fi & fantasy", "sci-fi and fantasy"]),
        Entry(name: "History", movieID: 36, tvID: 36, aliases: []),
        Entry(name: "Horror", movieID: 27, tvID: 27, aliases: []),
        Entry(name: "Music", movieID: 10402, tvID: 10402, aliases: ["musical"]),
        Entry(name: "Mystery", movieID: 9648, tvID: 9648, aliases: []),
        Entry(name: "Romance", movieID: 10749, tvID: 10749, aliases: ["romantic"]),
        Entry(name: "Sci-Fi", movieID: 878, tvID: 10765, aliases: ["science fiction", "sci fi", "sci-fi & fantasy", "sci-fi and fantasy", "scifi"]),
        Entry(name: "TV Movie", movieID: 10770, tvID: 10770, aliases: ["tv film"]),
        Entry(name: "Thriller", movieID: 53, tvID: 53, aliases: []),
        Entry(name: "War", movieID: 10752, tvID: 10768, aliases: ["war & politics", "war and politics"]),
        Entry(name: "Western", movieID: 37, tvID: 37, aliases: []),
        Entry(name: "Kids", movieID: 10762, tvID: 10762, aliases: []),
        Entry(name: "News", movieID: 10763, tvID: 10763, aliases: []),
        Entry(name: "Reality-TV", movieID: 10764, tvID: 10764, aliases: ["reality", "reality tv"]),
        Entry(name: "Soap", movieID: 10766, tvID: 10766, aliases: ["soap opera"]),
        Entry(name: "Talk", movieID: 10767, tvID: 10767, aliases: ["talk show", "talk-show"]),
        Entry(name: "Biography", movieID: -1, tvID: -1, aliases: ["biopic"]),
        Entry(name: "Film-Noir", movieID: -1, tvID: -1, aliases: ["film noir"]),
        Entry(name: "Sport", movieID: -1, tvID: -1, aliases: ["sports"])
    ]

    private static let byLookup: [String: Entry] = {
        var map: [String: Entry] = [:]
        for entry in entries {
            map[entry.name.lowercased()] = entry
            for alias in entry.aliases {
                map[alias] = entry
            }
        }
        return map
    }()

    private static let byMovieID: [Int: String] = {
        var map: [Int: String] = [:]
        for entry in entries where entry.movieID > 0 {
            map[entry.movieID] = entry.name
        }
        map[10759] = "Action"
        map[10765] = "Sci-Fi"
        map[10764] = "Reality-TV"
        map[10766] = "Soap"
        map[10767] = "Talk"
        map[10768] = "War"
        return map
    }()

    /// Maps a raw TMDB or Cinemeta genre label to its canonical name.
    public static func canonical(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        if let entry = byLookup[trimmed.lowercased()] {
            return entry.name
        }
        return trimmed
    }

    /// Canonicalizes and de-duplicates a list of genre names, preserving order.
    public static func canonicalGenres(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for name in raw {
            let canonical = canonical(name)
            let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Maps a TMDB genre ID from a list response (`genre_ids`) to a canonical name.
    public static func name(forTMDBGenreID id: Int) -> String? {
        byMovieID[id]
    }

    /// TMDB genre ID used with `/discover` for a canonical genre name and kind.
    /// Action & Adventure and Sci-Fi & Fantasy are combined IDs on TV.
    public static func tmdbID(for name: String, kind: TitleKind) -> Int? {
        let canonicalName = canonical(name)
        guard let entry = byLookup[canonicalName.lowercased()] else { return nil }
        let id = kind == .movie ? entry.movieID : entry.tvID
        return id > 0 ? id : nil
    }

    /// Genre label to query Cinemeta catalogs with. Cinemeta uses IMDb-style
    /// single genres, which match the canonical names.
    public static func cinemetaCatalogGenre(for name: String) -> String {
        canonical(name)
    }

    /// Deterministic ordering helper for tests and UI lists.
    public static func sortedByPreference(_ affinities: [String: Double]) -> [(genre: String, weight: Double)] {
        affinities
            .filter { $0.value > 0 }
            .map { (genre: $0.key, weight: $0.value) }
            .sorted { lhs, rhs in
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                return lhs.genre < rhs.genre
            }
    }
}
