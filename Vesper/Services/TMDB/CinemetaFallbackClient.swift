import Foundation

public enum CinemetaFallbackError: Error, LocalizedError, Equatable {
    case missingIMDbID
    case metaUnavailable

    public var errorDescription: String? {
        switch self {
        case .missingIMDbID:
            return "This Title has no IMDb ID for Cinemeta fallback."
        case .metaUnavailable:
            return "Cinemeta could not find metadata for this Title."
        }
    }
}

/// Automatic no-API-key metadata fallback backed by the Cinemeta Stremio
/// Addon (`v3-cinemeta.strem.io`). Maps Cinemeta catalogs, search results, and
/// full meta (including Episodes and IMDb IDs) into Vesper Titles so discovery
/// and Stremio Addon Streams keep working when TMDB is unavailable.
public struct CinemetaFallbackClient: Sendable {
    public static let manifestURL = URL(string: "https://v3-cinemeta.strem.io/manifest.json")!
    public static let addon = Addon(
        id: "com.linvo.cinemeta",
        name: "Cinemeta",
        manifestURL: manifestURL,
        version: "3.0.0",
        description: "Community metadata catalog fallback.",
        resources: ["catalog", "meta"],
        types: ["movie", "series"],
        catalogs: [
            AddonCatalog(id: "top", type: "movie", name: "Popular Movies"),
            AddonCatalog(id: "top", type: "series", name: "Popular Series")
        ]
    )

    public let stremioClient: StremioAddonClient

    public init(stremioClient: StremioAddonClient = StremioAddonClient()) {
        self.stremioClient = stremioClient
    }

    public init(session: URLSession, perAddonTimeout: TimeInterval = 12) {
        self.stremioClient = StremioAddonClient(
            session: session,
            perAddonTimeout: perAddonTimeout
        )
    }

    // MARK: - Catalogs

    public func topTitles(kind: TitleKind, limit: Int = 20) async throws -> [Title] {
        try await catalogTitles(kind: kind, catalogID: "top", limit: limit)
    }

    /// Fetches one of Cinemeta's real catalogs: `top`, `imdbRating`, or `top`
    /// with a `genre=<Name>` extra (for example `genre=Action`).
    public func catalogTitles(
        kind: TitleKind,
        catalogID: String,
        genre: String? = nil,
        limit: Int = 20,
        skip: Int = 0
    ) async throws -> [Title] {
        try await catalogEntries(
            kind: kind,
            catalogID: catalogID,
            genre: genre,
            limit: limit,
            skip: skip
        ).map(\.title)
    }

    /// Catalog Titles together with the cast and directors listed for them.
    public func catalogEntries(
        kind: TitleKind,
        catalogID: String,
        genre: String? = nil,
        limit: Int = 20,
        skip: Int = 0
    ) async throws -> [(title: Title, people: [String])] {
        let type = kind == .movie ? "movie" : "series"
        var extra: [String: String] = [:]
        if let genre = genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
            extra["genre"] = genre
        }
        if skip > 0 {
            extra["skip"] = String(skip)
        }
        let previews = try await stremioClient.fetchCatalog(
            addon: Self.addon,
            type: type,
            catalogID: catalogID,
            extra: extra
        )
        return previews.prefix(max(0, limit)).map { preview in
            (title(from: preview, kindHint: kind), preview.people ?? [])
        }
    }

    public func homeShelves(limit: Int = 20) async throws -> (movies: [Title], series: [Title]) {
        async let moviesResult = capture { try await topTitles(kind: .movie, limit: limit) }
        async let seriesResult = capture { try await topTitles(kind: .series, limit: limit) }
        let (movies, series) = await (moviesResult, seriesResult)
        switch (movies, series) {
        case (.success(let movies), .success(let series)):
            return (movies, series)
        case (.success(let movies), .failure):
            return (movies, [])
        case (.failure, .success(let series)):
            return ([], series)
        case (.failure(let error), .failure):
            throw error
        }
    }

    public func search(query: String) async throws -> [Title] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let movieResult = capture { try await searchTitles(type: "movie", kind: .movie, query: trimmed) }
        async let seriesResult = capture { try await searchTitles(type: "series", kind: .series, query: trimmed) }
        let (movies, series) = await (movieResult, seriesResult)

        let collected: [Title]
        let firstError: Error?
        switch (movies, series) {
        case (.success(let movies), .success(let series)):
            collected = movies + series
            firstError = nil
        case (.success(let movies), .failure(let error)):
            collected = movies
            firstError = error
        case (.failure(let error), .success(let series)):
            collected = series
            firstError = error
        case (.failure(let error), .failure):
            throw error
        }

        if collected.isEmpty, let firstError {
            throw firstError
        }

        var seen = Set<String>()
        return collected.filter { seen.insert($0.id).inserted }
    }

    private func searchTitles(type: String, kind: TitleKind, query: String) async throws -> [Title] {
        let previews = try await stremioClient.fetchCatalog(
            addon: Self.addon,
            type: type,
            catalogID: "top",
            extra: ["search": query]
        )
        return previews.map { title(from: $0, kindHint: kind) }
    }

    // MARK: - Meta & Episodes

    public func titleDetails(imdbID: String, kind: TitleKind) async throws -> TitleDetails? {
        let trimmed = imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let type = kind == .movie ? "movie" : "series"
        guard let meta = try await stremioClient.fetchMeta(
            addon: Self.addon,
            type: type,
            id: trimmed
        ) else {
            return nil
        }
        // For a film it does not know, Cinemeta answers with nothing but the
        // ID. That must not replace the name and pictures already known.
        guard !meta.name.isEmpty, meta.name != meta.id else { return nil }
        return titleDetails(from: meta, kindHint: kind, explicitIMDbID: trimmed)
    }

    /// Resolves an IMDb ID for a Title that only has a TMDB identity/name,
    /// then returns full Cinemeta metadata. Useful when TMDB is down before
    /// `external_ids` has been loaded.
    public func titleDetails(matching title: Title) async throws -> TitleDetails? {
        if let imdbID = title.externalIDs.imdbID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !imdbID.isEmpty {
            return try await titleDetails(imdbID: imdbID, kind: title.kind)
        }
        let candidates = try await search(query: title.name)
        let match = candidates.first(where: {
            $0.kind == title.kind
                && $0.name.localizedCaseInsensitiveCompare(title.name) == .orderedSame
        }) ?? candidates.first(where: { $0.kind == title.kind }) ?? candidates.first
        guard let imdbID = match?.externalIDs.imdbID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !imdbID.isEmpty else {
            return nil
        }
        return try await titleDetails(imdbID: imdbID, kind: title.kind)
    }

    public func seasonEpisodes(for title: Title, seasonNumber: Int) async throws -> [Episode] {
        guard let imdbID = title.externalIDs.imdbID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !imdbID.isEmpty else {
            return []
        }
        let type = title.kind == .movie ? "movie" : "series"
        guard let meta = try await stremioClient.fetchMeta(
            addon: Self.addon,
            type: type,
            id: imdbID
        ) else {
            return []
        }
        return episodes(from: meta, for: title, seasonNumber: seasonNumber)
    }

    // MARK: - Mapping

    public func title(from preview: StremioMetaPreview, kindHint: TitleKind? = nil) -> Title {
        let rawID = preview.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = resolvedKind(preview.type, fallback: kindHint)
        let imdbID = rawID.isEmpty ? nil : rawID
        return Title(
            tmdbID: Self.fallbackTMDBID(for: rawID),
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: preview.name,
            kind: kind,
            overview: preview.description ?? "",
            posterPath: preview.poster?.absoluteString,
            backdropPath: preview.background?.absoluteString,
            releaseDate: normalizedReleaseDate(preview.releaseInfo),
            genres: preview.genres,
            rating: preview.imdbRating,
            logoPath: preview.logo?.absoluteString
        )
    }

    public func title(
        from meta: StremioMeta,
        kindHint: TitleKind? = nil,
        explicitIMDbID: String? = nil
    ) -> Title {
        let kind = resolvedKind(meta.type, fallback: kindHint)
        let imdbID = [meta.id, explicitIMDbID ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let seasonNumbers = Set(meta.videos.compactMap(\.season).filter { $0 >= 0 })
        let derivedSeasons: Int? = {
            if let maxSeason = seasonNumbers.max(), maxSeason > 0 {
                return maxSeason
            }
            return nil
        }()

        return Title(
            tmdbID: Self.fallbackTMDBID(for: imdbID ?? meta.name),
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: meta.name,
            kind: kind,
            overview: meta.description ?? "",
            posterPath: meta.poster?.absoluteString,
            backdropPath: meta.background?.absoluteString,
            releaseDate: normalizedReleaseDate(meta.releaseInfo),
            genres: meta.genres,
            runtimeMinutes: Self.parseRuntimeMinutes(meta.runtime),
            rating: meta.imdbRating,
            numberOfSeasons: derivedSeasons,
            logoPath: meta.logo?.absoluteString
        )
    }

    public func titleDetails(
        from meta: StremioMeta,
        kindHint: TitleKind? = nil,
        explicitIMDbID: String? = nil
    ) -> TitleDetails {
        let mappedTitle = title(
            from: meta,
            kindHint: kindHint,
            explicitIMDbID: explicitIMDbID
        )
        let cast = meta.cast.enumerated().map { index, name in
            CastMember(id: index, name: name, order: index)
        }
        let directors = meta.director.map { CreditPerson(name: $0) }
        let writers = (meta.writer ?? []).map { CreditPerson(name: $0) }
        let countries = Self.splitList(meta.country)
        let languages = Self.splitList(meta.language)

        let seasonCounts = Dictionary(
            grouping: meta.videos.compactMap { video -> Int? in
                guard let season = video.season, season >= 0 else { return nil }
                return season
            },
            by: { $0 }
        )
        var seasons: [SeasonSummary] = seasonCounts.keys.sorted().map { seasonNumber in
            SeasonSummary(
                seasonNumber: seasonNumber,
                name: "Season \(seasonNumber)",
                episodeCount: seasonCounts[seasonNumber]?.count
            )
        }
        if seasons.isEmpty, let count = mappedTitle.numberOfSeasons, count > 0 {
            seasons = (1...count).map { number in
                SeasonSummary(seasonNumber: number, name: "Season \(number)")
            }
        }

        return TitleDetails(
            title: mappedTitle,
            cast: cast,
            logoPath: meta.logo?.absoluteString,
            trailerYouTubeKey: nil,
            seasons: seasons,
            directors: directors,
            writers: writers,
            countries: countries,
            languages: languages
        )
    }

    private static func splitList(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        return raw
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func episodes(
        from meta: StremioMeta,
        for title: Title,
        seasonNumber: Int
    ) -> [Episode] {
        meta.videos.compactMap { video -> Episode? in
            guard let episodeNumber = video.episode else { return nil }
            let season = video.season ?? seasonNumber
            guard season == seasonNumber else { return nil }
            let name = (video.title?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 }
                ?? "Episode \(episodeNumber)"
            return Episode(
                titleID: title.id,
                seasonNumber: season,
                episodeNumber: episodeNumber,
                name: name,
                overview: video.overview ?? "",
                stillPath: video.thumbnail?.absoluteString,
                airDate: video.released
            )
        }
        .sorted { $0.episodeNumber < $1.episodeNumber }
    }

    // MARK: - Stable fallback identity

    public static func fallbackTMDBID(for imdbID: String) -> Int {
        let trimmed = imdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in trimmed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let positive = Int(hash % UInt64(max(1, Int(Int32.max) - 1))) + 1
        return -positive
    }

    // MARK: - Helpers

    private func resolvedKind(_ rawType: String?, fallback: TitleKind?) -> TitleKind {
        switch rawType?.lowercased() {
        case "series", "tv", "show":
            return .series
        case "movie", "film":
            return .movie
        default:
            return fallback ?? .movie
        }
    }

    private func normalizedReleaseDate(_ releaseInfo: String?) -> String? {
        guard let raw = releaseInfo?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private static func parseRuntimeMinutes(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let lowered = raw.lowercased()
        let numbers = lowered
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
        if lowered.contains("h"), let hours = numbers.first {
            let minutes = numbers.count > 1 ? numbers[1] : 0
            return hours * 60 + minutes
        }
        return numbers.first
    }

    private func capture<T: Sendable>(
        _ operation: @escaping () async throws -> T
    ) async -> Result<T, Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }
}
