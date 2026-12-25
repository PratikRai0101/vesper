import Foundation

// MARK: - Discovery models

/// A list entry enriched with the fields TMDB list endpoints return beyond
/// `Title` (vote count, original language, popularity).
public struct TMDBListEntry: Codable, Sendable, Hashable {
    public var title: Title
    public var voteCount: Int?
    public var originalLanguage: String?
    public var popularity: Double?

    public init(
        title: Title,
        voteCount: Int? = nil,
        originalLanguage: String? = nil,
        popularity: Double? = nil
    ) {
        self.title = title
        self.voteCount = voteCount
        self.originalLanguage = originalLanguage
        self.popularity = popularity
    }
}

/// A keyword or person attached to a Title, with its TMDB ID when known so
/// `/discover` can query by it.
public struct TMDBTasteTerm: Codable, Sendable, Hashable {
    public var id: Int?
    public var name: String

    public init(id: Int? = nil, name: String) {
        self.id = id
        self.name = name
    }
}

/// Everything the recommendation engine needs to describe a Title's taste
/// features, fetched in a single TMDB request (`append_to_response`).
public struct TMDBTasteMetadata: Codable, Sendable, Hashable {
    public var title: Title
    public var keywords: [TMDBTasteTerm]
    public var people: [TMDBTasteTerm]
    public var originalLanguage: String?
    public var voteCount: Int?
    public var popularity: Double?

    public init(
        title: Title,
        keywords: [TMDBTasteTerm] = [],
        people: [TMDBTasteTerm] = [],
        originalLanguage: String? = nil,
        voteCount: Int? = nil,
        popularity: Double? = nil
    ) {
        self.title = title
        self.keywords = keywords
        self.people = people
        self.originalLanguage = originalLanguage
        self.voteCount = voteCount
        self.popularity = popularity
    }
}

// MARK: - Discovery endpoints

extension TMDBClient {
    /// `GET /{movie|tv}/{id}/recommendations`
    public func recommendations(
        tmdbID: Int,
        kind: TitleKind,
        page: Int = 1
    ) async throws -> [TMDBListEntry] {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/\(tmdbID)/recommendations",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        return Self.listEntries(from: json, defaultKind: kind)
    }

    /// `GET /{movie|tv}/{id}/similar`
    public func similar(
        tmdbID: Int,
        kind: TitleKind,
        page: Int = 1
    ) async throws -> [TMDBListEntry] {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/\(tmdbID)/similar",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        return Self.listEntries(from: json, defaultKind: kind)
    }

    /// Same results as `trending(kind:page:)` but keeps vote counts, original
    /// language, and popularity for candidate scoring.
    public func trendingEntries(kind: TitleKind? = nil, page: Int = 1) async throws -> [TMDBListEntry] {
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
        return Self.listEntries(from: json, defaultKind: kind)
    }

    /// `GET /discover/{movie|tv}` filtered by genres, keywords, or people.
    public func discover(
        kind: TitleKind,
        genreIDs: [Int] = [],
        keywordIDs: [Int] = [],
        personIDs: [Int] = [],
        companyIDs: [Int] = [],
        sortBy: String = "popularity.desc",
        voteCountMinimum: Int = 50,
        page: Int = 1
    ) async throws -> [TMDBListEntry] {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "sort_by", value: sortBy),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "include_adult", value: "false"),
            URLQueryItem(name: "vote_count.gte", value: String(max(0, voteCountMinimum)))
        ]
        if !genreIDs.isEmpty {
            items.append(URLQueryItem(name: "with_genres", value: genreIDs.map(String.init).joined(separator: ",")))
        }
        if !keywordIDs.isEmpty {
            items.append(URLQueryItem(name: "with_keywords", value: keywordIDs.map(String.init).joined(separator: ",")))
        }
        if !personIDs.isEmpty {
            items.append(URLQueryItem(name: "with_people", value: personIDs.map(String.init).joined(separator: ",")))
        }
        if !companyIDs.isEmpty {
            items.append(URLQueryItem(name: "with_companies", value: companyIDs.map(String.init).joined(separator: ",")))
        }
        let json = try await request(path: "discover/\(Self.pathSegment(for: kind))", queryItems: items)
        return Self.listEntries(from: json, defaultKind: kind)
    }

    /// Parts of a TMDB collection, in release order.
    public func collectionTitles(collectionID: Int) async throws -> [TMDBListEntry] {
        let json = try await request(path: "collection/\(collectionID)", queryItems: [])
        let parts = Self.dictionaryArray(json["parts"])
        return Self.listEntries(from: ["results": parts], defaultKind: .movie)
    }

    /// Full taste metadata for a Title: genres, keywords, directors, cast,
    /// original language, vote count, and popularity.
    public func tasteMetadata(tmdbID: Int, kind: TitleKind) async throws -> TMDBTasteMetadata {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/\(tmdbID)",
            queryItems: [
                URLQueryItem(name: "append_to_response", value: "keywords,credits,external_ids")
            ]
        )

        let externalDict = json["external_ids"] as? [String: Any]
        let imdbID = Self.nonEmptyString(externalDict?["imdb_id"])
            ?? Self.nonEmptyString(json["imdb_id"])
        guard let title = Self.title(from: json, defaultKind: kind, explicitIMDbID: imdbID) else {
            throw TMDBError.invalidResponse
        }

        // Keywords: movies return `keywords.keywords`, series return `keywords.results`.
        var keywords: [TMDBTasteTerm] = []
        if let keywordDict = json["keywords"] as? [String: Any] {
            let raw = Self.dictionaryArray(keywordDict["keywords"])
                + Self.dictionaryArray(keywordDict["results"])
            keywords = Self.uniqueTasteTerms(raw.compactMap { term in
                guard let name = Self.nonEmptyString(term["name"]) else { return nil }
                return TMDBTasteTerm(id: Self.int(term["id"]), name: name)
            })
        }

        // Directors and series creators first, then top-billed cast.
        var people: [TMDBTasteTerm] = []
        for creator in Self.dictionaryArray(json["created_by"]) {
            if let name = Self.nonEmptyString(creator["name"]) {
                people.append(TMDBTasteTerm(id: Self.int(creator["id"]), name: name))
            }
        }
        if let credits = json["credits"] as? [String: Any] {
            let crew = Self.dictionaryArray(credits["crew"])
            for member in crew where (member["job"] as? String)?.lowercased() == "director" {
                if let name = Self.nonEmptyString(member["name"]) {
                    people.append(TMDBTasteTerm(id: Self.int(member["id"]), name: name))
                }
            }
            let cast = Self.dictionaryArray(credits["cast"])
                .sorted { lhs, rhs in
                    let left = Self.int(lhs["order"]) ?? Int.max
                    let right = Self.int(rhs["order"]) ?? Int.max
                    return left < right
                }
                .prefix(6)
            for member in cast {
                if let name = Self.nonEmptyString(member["name"]) {
                    people.append(TMDBTasteTerm(id: Self.int(member["id"]), name: name))
                }
            }
        }

        return TMDBTasteMetadata(
            title: title,
            keywords: keywords,
            people: Self.uniqueTasteTerms(people),
            originalLanguage: Self.nonEmptyString(json["original_language"]),
            voteCount: Self.int(json["vote_count"]),
            popularity: Self.double(json["popularity"])
        )
    }

    // MARK: - List mapping

    /// Maps a raw TMDB list response to entries, translating `genre_ids` into
    /// canonical genre names so list results carry usable genres.
    static func listEntries(
        from json: [String: Any],
        defaultKind: TitleKind?
    ) -> [TMDBListEntry] {
        let results = dictionaryArray(json["results"])
        return results.compactMap { raw in
            var enriched = raw
            if enriched["genres"] == nil {
                let genreIDs = (raw["genre_ids"] as? [Any])?.compactMap { int($0) } ?? []
                let names = genreIDs.compactMap { GenreVocabulary.name(forTMDBGenreID: $0) }
                enriched["genres"] = GenreVocabulary.canonicalGenres(names)
            }
            guard let title = title(from: enriched, defaultKind: defaultKind) else {
                return nil
            }
            return TMDBListEntry(
                title: title,
                voteCount: int(raw["vote_count"]),
                originalLanguage: nonEmptyString(raw["original_language"]),
                popularity: double(raw["popularity"])
            )
        }
    }

    private static func uniqueTasteTerms(_ terms: [TMDBTasteTerm]) -> [TMDBTasteTerm] {
        var seen = Set<String>()
        var result: [TMDBTasteTerm] = []
        for term in terms {
            let trimmed = term.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(TMDBTasteTerm(id: term.id, name: trimmed))
            }
        }
        return result
    }
}
