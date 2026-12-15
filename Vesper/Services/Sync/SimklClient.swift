import Foundation

/// Per-Profile Simkl client: PIN OAuth, scrobbling, library history, and
/// watchlist writes. Tokens are passed per call and never logged.
public struct SimklClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.simkl.com")!

    public let session: URLSession
    public let baseURL: URL
    public let clientID: String
    public let appName: String
    public let appVersion: String

    public init(
        clientID: String,
        appName: String = "vesper",
        appVersion: String = "1.0",
        session: URLSession = .shared,
        baseURL: URL = SimklClient.defaultBaseURL
    ) {
        self.clientID = clientID
        self.appName = appName
        self.appVersion = appVersion
        self.session = session
        self.baseURL = baseURL
    }

    // MARK: - PIN OAuth

    public func requestPin(redirect: String? = nil) async throws -> SimklPinCode {
        guard !clientID.isEmpty else { throw TrackerAPIError.missingClientCredentials }
        var extra: [URLQueryItem] = []
        if let redirect, !redirect.isEmpty {
            extra.append(URLQueryItem(name: "redirect", value: redirect))
        }
        let (data, status) = try await sendRaw(
            method: "GET",
            path: "oauth/pin",
            body: nil,
            accessToken: nil,
            extraQueryItems: extra
        )
        guard (200...299).contains(status) else {
            throw TrackerAPIError.httpStatus(status, TrackerParsing.errorMessage(from: data))
        }
        let json = try TrackerParsing.jsonObject(from: data)
        let userCode = TrackerParsing.nonEmptyString(json["user_code"])
            ?? TrackerParsing.nonEmptyString(json["device_code"])
        guard let userCode else { throw TrackerAPIError.invalidResponse }
        let verificationURL = (
            TrackerParsing.nonEmptyString(json["verification_uri"])
                ?? TrackerParsing.nonEmptyString(json["verification_url"])
        ).flatMap(URL.init(string:))
        return SimklPinCode(
            userCode: userCode,
            verificationURL: verificationURL,
            expiresIn: TrackerParsing.int(json["expires_in"]) ?? 900,
            interval: TrackerParsing.int(json["interval"]) ?? 5
        )
    }

    public func pollPin(userCode: String) async throws -> SimklPinPollResult {
        guard !clientID.isEmpty else { throw TrackerAPIError.missingClientCredentials }
        let encoded = userCode.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? userCode
        let (data, status) = try await sendRaw(
            method: "GET",
            path: "oauth/pin/\(encoded)",
            body: nil,
            accessToken: nil
        )
        if status == 404 {
            return .expired
        }
        if status == 429 {
            return .pending
        }
        guard (200...299).contains(status) else {
            throw TrackerAPIError.httpStatus(status, TrackerParsing.errorMessage(from: data))
        }
        guard let json = try? TrackerParsing.jsonObject(from: data) else {
            throw TrackerAPIError.invalidResponse
        }
        if let accessToken = TrackerParsing.nonEmptyString(json["access_token"]) {
            return .authorized(
                TrackerCredentials(
                    accessToken: accessToken,
                    refreshToken: TrackerParsing.nonEmptyString(json["refresh_token"]),
                    expiresAt: nil,
                    username: nil
                )
            )
        }
        let result = (json["result"] as? String)?.uppercased()
        if result == "KO" {
            return .pending
        }
        if json["device_code"] != nil || json["user_code"] != nil {
            return .expired
        }
        if result == "OK" {
            return .pending
        }
        throw TrackerAPIError.invalidResponse
    }

    // MARK: - Scrobbling

    /// `progress` is a percentage from 0 to 100, matching Simkl's API.
    public func scrobble(
        action: ScrobbleAction,
        target: WatchTarget,
        progress: Double,
        accessToken: String,
        title: Title? = nil
    ) async throws {
        guard let body = makeScrobbleBody(
            target: target,
            progress: progress,
            title: title
        ) else {
            throw TrackerAPIError.invalidTarget
        }
        _ = try await sendJSON(
            method: "POST",
            path: "scrobble/\(action.rawValue)",
            body: body,
            accessToken: accessToken
        )
    }

    private func makeScrobbleBody(
        target: WatchTarget,
        progress: Double,
        title: Title?
    ) -> [String: Any]? {
        let clamped = min(100, max(0, progress))
        switch target {
        case .title(let titleID):
            guard let tmdbID = title?.tmdbID ?? TrackerParsing.tmdbID(from: titleID) else {
                return nil
            }
            var media = makeMediaObject(
                tmdbID: tmdbID,
                imdbID: title?.imdbID,
                title: title?.name,
                year: TrackerParsing.year(from: title?.releaseDate)
            )
            if media["title"] == nil, let title { media["title"] = title.name }
            return ["progress": clamped, "movie": media]
        case .episode(let titleID, let seasonNumber, let episodeNumber):
            guard let showTMDB = title?.tmdbID ?? TrackerParsing.tmdbID(from: titleID) else {
                return nil
            }
            var show = makeMediaObject(
                tmdbID: showTMDB,
                imdbID: title?.imdbID,
                title: title?.name,
                year: TrackerParsing.year(from: title?.releaseDate)
            )
            if show["title"] == nil, let title { show["title"] = title.name }
            return [
                "progress": clamped,
                "show": show,
                "episode": [
                    "season": seasonNumber,
                    "number": episodeNumber
                ]
            ]
        }
    }

    private func makeMediaObject(
        tmdbID: Int,
        imdbID: String?,
        title: String?,
        year: Int?
    ) -> [String: Any] {
        var ids: [String: Any] = ["tmdb": String(tmdbID)]
        if let imdbID, !imdbID.isEmpty {
            ids["imdb"] = imdbID
        }
        var media: [String: Any] = ["ids": ids]
        if let title, !title.isEmpty {
            media["title"] = title
        }
        if let year {
            media["year"] = year
        }
        return media
    }

    // MARK: - Library / History

    public func fetchAllItems(accessToken: String) async throws -> [SimklMediaItem] {
        let data = try await sendJSON(
            method: "GET",
            path: "sync/all-items",
            body: nil,
            accessToken: accessToken,
            extraQueryItems: [
                URLQueryItem(name: "extended", value: "full"),
                URLQueryItem(name: "episode_watched_at", value: "yes")
            ]
        )
        let root = try TrackerParsing.jsonObject(from: data)
        var items: [SimklMediaItem] = []

        if let movies = root["movies"] as? [[String: Any]] {
            items.append(contentsOf: movies.compactMap { Self.mediaItem(from: $0, kind: .movie, mediaKey: "movie") })
        }
        if let shows = root["shows"] as? [[String: Any]] {
            items.append(contentsOf: shows.compactMap { Self.mediaItem(from: $0, kind: .series, mediaKey: "show") })
        }
        if let anime = root["anime"] as? [[String: Any]] {
            items.append(contentsOf: anime.compactMap { Self.mediaItem(from: $0, kind: .series, mediaKey: "anime") })
        }
        return items
    }

    private static func mediaItem(
        from entry: [String: Any],
        kind: TitleKind,
        mediaKey: String
    ) -> SimklMediaItem? {
        guard let media = (entry[mediaKey] as? [String: Any]) ?? (entry["show"] as? [String: Any])
            ?? (entry["movie"] as? [String: Any]) ?? (entry["anime"] as? [String: Any]) else {
            return nil
        }
        let ids = media["ids"] as? [String: Any]
        guard let tmdbID = TrackerParsing.int(ids?["tmdb"]) else { return nil }
        let imdbID = TrackerParsing.nonEmptyString(ids?["imdb"])
        let malID = TrackerParsing.int(ids?["mal"])
        let name = TrackerParsing.nonEmptyString(media["title"])
            ?? TrackerParsing.nonEmptyString(media["name"])
            ?? "Untitled"
        let year = TrackerParsing.int(media["year"])
        let title = Title(
            tmdbID: tmdbID,
            externalIDs: ExternalIDs(imdbID: imdbID, malID: malID),
            name: name,
            kind: kind,
            releaseDate: year.map(String.init)
        )

        var watchedEpisodes: [SimklWatchedEpisode] = []
        if let seasons = entry["seasons"] as? [[String: Any]] {
            for season in seasons {
                guard let seasonNumber = TrackerParsing.int(season["number"]),
                      let episodes = season["episodes"] as? [[String: Any]] else {
                    continue
                }
                for episode in episodes {
                    guard let episodeNumber = TrackerParsing.int(episode["number"]),
                          let watchedAt = TrackerParsing.parseDate(episode["watched_at"]) else {
                        continue
                    }
                    watchedEpisodes.append(
                        SimklWatchedEpisode(
                            seasonNumber: seasonNumber,
                            episodeNumber: episodeNumber,
                            watchedAt: watchedAt
                        )
                    )
                }
            }
        }
        watchedEpisodes.sort { lhs, rhs in
            if lhs.seasonNumber != rhs.seasonNumber { return lhs.seasonNumber < rhs.seasonNumber }
            return lhs.episodeNumber < rhs.episodeNumber
        }

        return SimklMediaItem(
            title: title,
            status: TrackerParsing.nonEmptyString(entry["status"]),
            addedToWatchlistAt: TrackerParsing.parseDate(entry["added_to_watchlist_at"]),
            lastWatchedAt: TrackerParsing.parseDate(entry["last_watched_at"]),
            watchedEpisodes: watchedEpisodes
        )
    }

    public func syncHistory(
        accessToken: String,
        watchProgress: [WatchProgress],
        titlesByID: [String: Title] = [:]
    ) async throws {
        var movies: [[String: Any]] = []
        var seenMovies = Set<String>()
        var showsByTitleID: [String: (title: Title?, ids: [String: Any], seasons: [Int: [[String: Any]]])] = [:]

        for progress in watchProgress where progress.isCompleted {
            let watchedAt = TrackerParsing.iso8601String(from: progress.updatedAt)
            switch progress.target {
            case .title(let titleID):
                let title = titlesByID[titleID]
                guard let tmdbID = title?.tmdbID ?? TrackerParsing.tmdbID(from: titleID) else {
                    continue
                }
                let key = "\(tmdbID)"
                guard seenMovies.insert(key).inserted else { continue }
                var item: [String: Any] = [
                    "watched_at": watchedAt,
                    "ids": makeIDs(tmdbID: tmdbID, imdbID: title?.imdbID, malID: title?.malID)
                ]
                if let title {
                    item["title"] = title.name
                    if let year = TrackerParsing.year(from: title.releaseDate) {
                        item["year"] = year
                    }
                }
                movies.append(item)
            case .episode(let titleID, let seasonNumber, let episodeNumber):
                let title = titlesByID[titleID]
                guard let tmdbID = title?.tmdbID ?? TrackerParsing.tmdbID(from: titleID) else {
                    continue
                }
                if showsByTitleID[titleID] == nil {
                    showsByTitleID[titleID] = (
                        title: title,
                        ids: makeIDs(tmdbID: tmdbID, imdbID: title?.imdbID, malID: title?.malID),
                        seasons: [:]
                    )
                }
                var seasonEpisodes = showsByTitleID[titleID]?.seasons[seasonNumber] ?? []
                if !seasonEpisodes.contains(where: { TrackerParsing.int($0["number"]) == episodeNumber }) {
                    seasonEpisodes.append([
                        "number": episodeNumber,
                        "watched_at": watchedAt
                    ])
                }
                showsByTitleID[titleID]?.seasons[seasonNumber] = seasonEpisodes
            }
        }

        var shows: [[String: Any]] = []
        for (_, group) in showsByTitleID {
            let seasons = group.seasons.keys.sorted().map { seasonNumber -> [String: Any] in
                let episodes = (group.seasons[seasonNumber] ?? []).sorted {
                    (TrackerParsing.int($0["number"]) ?? 0) < (TrackerParsing.int($1["number"]) ?? 0)
                }
                return ["number": seasonNumber, "episodes": episodes]
            }
            var show: [String: Any] = ["ids": group.ids, "seasons": seasons]
            if let title = group.title {
                show["title"] = title.name
                if let year = TrackerParsing.year(from: title.releaseDate) {
                    show["year"] = year
                }
            }
            shows.append(show)
        }

        guard !movies.isEmpty || !shows.isEmpty else { return }
        var body: [String: Any] = [:]
        if !movies.isEmpty { body["movies"] = movies }
        if !shows.isEmpty { body["shows"] = shows }

        _ = try await sendJSON(
            method: "POST",
            path: "sync/history",
            body: body,
            accessToken: accessToken
        )
    }

    public func addToWatchlist(title: Title, accessToken: String) async throws {
        var item: [String: Any] = [
            "to": "plantowatch",
            "ids": makeIDs(tmdbID: title.tmdbID, imdbID: title.imdbID, malID: title.malID)
        ]
        item["title"] = title.name
        if let year = TrackerParsing.year(from: title.releaseDate) {
            item["year"] = year
        }
        let key = title.kind == .movie ? "movies" : "shows"
        _ = try await sendJSON(
            method: "POST",
            path: "sync/add-to-list",
            body: [key: [item]],
            accessToken: accessToken
        )
    }

    private func makeIDs(tmdbID: Int, imdbID: String?, malID: Int?) -> [String: Any] {
        var ids: [String: Any] = ["tmdb": String(tmdbID)]
        if let imdbID, !imdbID.isEmpty { ids["imdb"] = imdbID }
        if let malID { ids["mal"] = String(malID) }
        return ids
    }

    // MARK: - Networking

    private func makeRequest(
        method: String,
        path: String,
        body: [String: Any]?,
        accessToken: String?,
        extraQueryItems: [URLQueryItem] = []
    ) throws -> URLRequest {
        let trimmedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: "\(trimmedBase)/\(trimmedPath)") else {
            throw TrackerAPIError.invalidURL
        }
        var queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "app-name", value: appName),
            URLQueryItem(name: "app-version", value: appVersion)
        ]
        queryItems.append(contentsOf: extraQueryItems)
        components.queryItems = queryItems
        guard let url = components.url else {
            throw TrackerAPIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("\(appName)/\(appVersion)", forHTTPHeaderField: "User-Agent")
        if !clientID.isEmpty {
            request.setValue(clientID, forHTTPHeaderField: "simkl-api-key")
        }
        if method == "POST" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let accessToken, !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func sendRaw(
        method: String,
        path: String,
        body: [String: Any]?,
        accessToken: String?,
        extraQueryItems: [URLQueryItem] = []
    ) async throws -> (Data, Int) {
        let request = try makeRequest(
            method: method,
            path: path,
            body: body,
            accessToken: accessToken,
            extraQueryItems: extraQueryItems
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw TrackerAPIError.invalidResponse
        }
        return (data, http.statusCode)
    }

    private func sendJSON(
        method: String,
        path: String,
        body: [String: Any]?,
        accessToken: String?,
        extraQueryItems: [URLQueryItem] = []
    ) async throws -> Data {
        let (data, status) = try await sendRaw(
            method: method,
            path: path,
            body: body,
            accessToken: accessToken,
            extraQueryItems: extraQueryItems
        )
        guard (200...299).contains(status) else {
            throw TrackerAPIError.httpStatus(status, TrackerParsing.errorMessage(from: data))
        }
        return data
    }
}
