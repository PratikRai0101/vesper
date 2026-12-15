import Foundation

/// Per-Profile Trakt client: device-code OAuth, scrobbling, playback progress,
/// and watchlist sync. Tokens are passed per call and never logged.
public struct TraktClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.trakt.tv")!

    public let session: URLSession
    public let baseURL: URL
    public let clientID: String
    public let clientSecret: String

    public init(
        clientID: String,
        clientSecret: String,
        session: URLSession = .shared,
        baseURL: URL = TraktClient.defaultBaseURL
    ) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.session = session
        self.baseURL = baseURL
    }

    // MARK: - OAuth device flow

    public func requestDeviceCode() async throws -> TraktDeviceCode {
        guard !clientID.isEmpty else { throw TrackerAPIError.missingClientCredentials }
        let data = try await sendJSON(
            method: "POST",
            path: "oauth/device/code",
            body: ["client_id": clientID],
            accessToken: nil
        )
        let json = try TrackerParsing.jsonObject(from: data)
        guard let deviceCode = TrackerParsing.nonEmptyString(json["device_code"]),
              let userCode = TrackerParsing.nonEmptyString(json["user_code"]) else {
            throw TrackerAPIError.invalidResponse
        }
        let verificationURL = TrackerParsing.nonEmptyString(json["verification_url"])
            .flatMap(URL.init(string:))
        return TraktDeviceCode(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verificationURL,
            expiresIn: TrackerParsing.int(json["expires_in"]) ?? 600,
            interval: TrackerParsing.int(json["interval"]) ?? 5
        )
    }

    public func pollDeviceToken(deviceCode: String) async throws -> TraktDevicePollResult {
        guard !clientID.isEmpty else { throw TrackerAPIError.missingClientCredentials }
        let body: [String: Any] = [
            "code": deviceCode,
            "client_id": clientID,
            "client_secret": clientSecret
        ]
        let (data, status) = try await sendRaw(
            method: "POST",
            path: "oauth/device/token",
            body: body,
            accessToken: nil
        )

        if (200...299).contains(status) {
            let credentials = try parseTokenResponse(data, fallbackRefreshToken: nil)
            return .authorized(credentials)
        }
        if status == 429 {
            return .slowDown
        }

        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = TrackerParsing.nonEmptyString(root["error"]) {
            switch error {
            case "authorization_pending":
                return .pending
            case "slow_down":
                return .slowDown
            case "expired_token":
                return .expired
            case "access_denied":
                return .denied
            default:
                throw TrackerAPIError.httpStatus(status, error)
            }
        }
        throw TrackerAPIError.httpStatus(status, TrackerParsing.errorMessage(from: data))
    }

    public func refreshToken(_ refreshToken: String) async throws -> TrackerCredentials {
        guard !clientID.isEmpty else { throw TrackerAPIError.missingClientCredentials }
        let body: [String: Any] = [
            "refresh_token": refreshToken,
            "client_id": clientID,
            "client_secret": clientSecret,
            "grant_type": "refresh_token",
            "redirect_uri": "urn:ietf:wg:oauth:2.0:oob"
        ]
        let data = try await sendJSON(
            method: "POST",
            path: "oauth/token",
            body: body,
            accessToken: nil
        )
        return try parseTokenResponse(data, fallbackRefreshToken: refreshToken)
    }

    private func parseTokenResponse(
        _ data: Data,
        fallbackRefreshToken: String?
    ) throws -> TrackerCredentials {
        let json = try TrackerParsing.jsonObject(from: data)
        guard let accessToken = TrackerParsing.nonEmptyString(json["access_token"]) else {
            throw TrackerAPIError.invalidResponse
        }
        let refresh = TrackerParsing.nonEmptyString(json["refresh_token"]) ?? fallbackRefreshToken
        let expiresIn = TrackerParsing.double(json["expires_in"]) ?? 7_776_000
        let createdAt = TrackerParsing.double(json["created_at"])
            ?? Date().timeIntervalSince1970
        let expiresAt = Date(timeIntervalSince1970: createdAt + expiresIn)
        return TrackerCredentials(
            accessToken: accessToken,
            refreshToken: refresh,
            expiresAt: expiresAt,
            username: nil
        )
    }

    // MARK: - Scrobbling

    /// `progress` is a percentage from 0 to 100, matching Trakt's API.
    public func scrobble(
        action: ScrobbleAction,
        target: WatchTarget,
        progress: Double,
        accessToken: String,
        title: Title? = nil
    ) async throws {
        guard let json = makeScrobbleBody(
            target: target,
            progress: progress,
            title: title
        ) else {
            throw TrackerAPIError.invalidTarget
        }
        _ = try await sendJSON(
            method: "POST",
            path: "scrobble/\(action.rawValue)",
            body: json,
            accessToken: accessToken
        )
    }

    private func makeScrobbleBody(
        target: WatchTarget,
        progress: Double,
        title: Title?
    ) -> [String: Any]? {
        let clampedProgress = min(100, max(0, progress))
        switch target {
        case .title(let titleID):
            guard let tmdbID = title?.tmdbID ?? TrackerParsing.tmdbID(from: titleID) else {
                return nil
            }
            var ids: [String: Any] = ["tmdb": tmdbID]
            if let imdb = title?.imdbID, !imdb.isEmpty {
                ids["imdb"] = imdb
            }
            return [
                "progress": clampedProgress,
                "movie": ["ids": ids]
            ]
        case .episode(let titleID, let seasonNumber, let episodeNumber):
            guard let showTMDB = title?.tmdbID ?? TrackerParsing.tmdbID(from: titleID) else {
                return nil
            }
            var showIDs: [String: Any] = ["tmdb": showTMDB]
            if let imdb = title?.imdbID, !imdb.isEmpty {
                showIDs["imdb"] = imdb
            }
            var body: [String: Any] = [
                "progress": clampedProgress,
                "show": ["ids": showIDs],
                "episode": [
                    "season": seasonNumber,
                    "number": episodeNumber
                ]
            ]
            if let title {
                body["show"] = {
                    var show: [String: Any] = ["ids": showIDs]
                    show["title"] = title.name
                    if let year = TrackerParsing.year(from: title.releaseDate) {
                        show["year"] = year
                    }
                    return show
                }()
            }
            return body
        }
    }

    // MARK: - Playback progress

    public func fetchPlaybackProgress(accessToken: String) async throws -> [TraktPlaybackProgress] {
        let data = try await sendJSON(
            method: "GET",
            path: "sync/playback",
            body: nil,
            accessToken: accessToken
        )
        let items = try TrackerParsing.jsonArray(from: data)
        return items.compactMap { item -> TraktPlaybackProgress? in
            let progress = TrackerParsing.double(item["progress"]) ?? 0
            let updatedAt = TrackerParsing.parseDate(item["paused_at"])
                ?? TrackerParsing.parseDate(item["updated_at"])
                ?? .distantPast

            if let movie = item["movie"] as? [String: Any] {
                let ids = movie["ids"] as? [String: Any]
                guard let tmdbID = TrackerParsing.int(ids?["tmdb"]) else { return nil }
                return TraktPlaybackProgress(
                    target: .title(titleID: "tmdb:\(tmdbID)"),
                    progressPercent: progress,
                    updatedAt: updatedAt
                )
            }

            if let episode = item["episode"] as? [String: Any] {
                let show = item["show"] as? [String: Any]
                let showIDs = show?["ids"] as? [String: Any]
                guard let showTMDB = TrackerParsing.int(showIDs?["tmdb"]),
                      let season = TrackerParsing.int(episode["season"]),
                      let number = TrackerParsing.int(episode["number"]) else {
                    return nil
                }
                return TraktPlaybackProgress(
                    target: .episode(
                        titleID: "tmdb:\(showTMDB)",
                        seasonNumber: season,
                        episodeNumber: number
                    ),
                    progressPercent: progress,
                    updatedAt: updatedAt
                )
            }
            return nil
        }
    }

    // MARK: - Watchlist / Library

    public func fetchWatchlist(accessToken: String) async throws -> [Title] {
        let data = try await sendJSON(
            method: "GET",
            path: "sync/watchlist",
            body: nil,
            accessToken: accessToken
        )
        let items = try TrackerParsing.jsonArray(from: data)
        var seen = Set<String>()
        var titles: [Title] = []
        for item in items {
            let kind: TitleKind
            let media: [String: Any]?
            if let movie = item["movie"] as? [String: Any] {
                kind = .movie
                media = movie
            } else if let show = (item["show"] as? [String: Any]) ?? (item["tv"] as? [String: Any]) {
                kind = .series
                media = show
            } else {
                continue
            }
            guard let media else { continue }
            let ids = media["ids"] as? [String: Any]
            guard let tmdbID = TrackerParsing.int(ids?["tmdb"]) else { continue }
            let name = TrackerParsing.nonEmptyString(media["title"])
                ?? TrackerParsing.nonEmptyString(media["name"])
                ?? "Untitled"
            let imdbID = TrackerParsing.nonEmptyString(ids?["imdb"])
            let year = TrackerParsing.int(media["year"])
            let title = Title(
                tmdbID: tmdbID,
                externalIDs: ExternalIDs(imdbID: imdbID),
                name: name,
                kind: kind,
                releaseDate: year.map(String.init)
            )
            if seen.insert(title.id).inserted {
                titles.append(title)
            }
        }
        return titles
    }

    public func addToWatchlist(title: Title, accessToken: String) async throws {
        try await mutateWatchlist(title: title, accessToken: accessToken, remove: false)
    }

    public func removeFromWatchlist(title: Title, accessToken: String) async throws {
        try await mutateWatchlist(title: title, accessToken: accessToken, remove: true)
    }

    private func mutateWatchlist(
        title: Title,
        accessToken: String,
        remove: Bool
    ) async throws {
        var ids: [String: Any] = ["tmdb": title.tmdbID]
        if let imdb = title.imdbID, !imdb.isEmpty {
            ids["imdb"] = imdb
        }
        let key = title.kind == .movie ? "movies" : "shows"
        let body: [String: Any] = [key: [["ids": ids]]]
        let path = remove ? "sync/watchlist/remove" : "sync/watchlist"
        _ = try await sendJSON(
            method: "POST",
            path: path,
            body: body,
            accessToken: accessToken
        )
    }

    // MARK: - Networking

    private func makeRequest(
        method: String,
        path: String,
        body: [String: Any]?,
        accessToken: String?
    ) throws -> URLRequest {
        let trimmedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmedBase)/\(trimmedPath)") else {
            throw TrackerAPIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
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
        accessToken: String?
    ) async throws -> (Data, Int) {
        let request = try makeRequest(
            method: method,
            path: path,
            body: body,
            accessToken: accessToken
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
        accessToken: String?
    ) async throws -> Data {
        let (data, status) = try await sendRaw(
            method: method,
            path: path,
            body: body,
            accessToken: accessToken
        )
        guard (200...299).contains(status) else {
            throw TrackerAPIError.httpStatus(status, TrackerParsing.errorMessage(from: data))
        }
        return data
    }
}
