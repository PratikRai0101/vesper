import Foundation

/// Canonical TMDB metadata spine client (ADR-0003). The API key is provided
/// dynamically so Settings changes take effect without rebuilding the client.
public struct TMDBClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.themoviedb.org/3")!
    /// TMDB's second official API hostname, used as the failover candidate
    /// when the configured base URL is the default.
    public static let alternateBaseURL = URL(string: "https://api.tmdb.org/3")!

    public let session: URLSession
    public var baseURL: URL { baseURLProvider() ?? TMDBClient.defaultBaseURL }
    public let language: String
    public let maxAttempts: Int
    public let retryDelay: TimeInterval
    public let requestTimeout: TimeInterval
    public let hedgeDelay: TimeInterval
    public let overallTimeout: TimeInterval
    public let retryAfterCap: TimeInterval
    private let apiKeyProvider: @Sendable () -> String?
    private let baseURLProvider: @Sendable () -> URL?
    private let responseCache: TMDBResponseCache
    private let cacheEnabled: Bool
    let failoverState: TMDBHostFailoverState

    public init(
        session: URLSession = .shared,
        baseURL: URL = TMDBClient.defaultBaseURL,
        language: String = "en-US",
        apiKeyProvider: @escaping @Sendable () -> String?,
        maxAttempts: Int = 3,
        retryDelay: TimeInterval = 0.35,
        requestTimeout: TimeInterval = 12,
        responseCache: TMDBResponseCache = TMDBResponseCache(),
        cacheEnabled: Bool = true,
        hedgeDelay: TimeInterval = 1.5,
        overallTimeout: TimeInterval = 10,
        retryAfterCap: TimeInterval = 2,
        networkPathObserver: NetworkPathObserver? = .shared
    ) {
        self.init(
            session: session,
            language: language,
            apiKeyProvider: apiKeyProvider,
            baseURLProvider: { baseURL },
            maxAttempts: maxAttempts,
            retryDelay: retryDelay,
            requestTimeout: requestTimeout,
            responseCache: responseCache,
            cacheEnabled: cacheEnabled,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout,
            retryAfterCap: retryAfterCap,
            networkPathObserver: networkPathObserver
        )
    }

    public init(
        session: URLSession = .shared,
        language: String = "en-US",
        apiKeyProvider: @escaping @Sendable () -> String?,
        baseURLProvider: @escaping @Sendable () -> URL?,
        maxAttempts: Int = 3,
        retryDelay: TimeInterval = 0.35,
        requestTimeout: TimeInterval = 12,
        responseCache: TMDBResponseCache = TMDBResponseCache(),
        cacheEnabled: Bool = true,
        hedgeDelay: TimeInterval = 1.5,
        overallTimeout: TimeInterval = 10,
        retryAfterCap: TimeInterval = 2,
        networkPathObserver: NetworkPathObserver? = .shared
    ) {
        self.session = session
        self.language = language
        self.apiKeyProvider = apiKeyProvider
        self.baseURLProvider = baseURLProvider
        self.maxAttempts = max(1, maxAttempts)
        self.retryDelay = max(0, retryDelay)
        self.requestTimeout = max(0.1, requestTimeout)
        self.hedgeDelay = max(0, hedgeDelay)
        self.overallTimeout = max(0.1, overallTimeout)
        self.retryAfterCap = max(0, retryAfterCap)
        self.responseCache = responseCache
        self.cacheEnabled = cacheEnabled
        self.failoverState = TMDBHostFailoverState(observer: networkPathObserver)
    }

    public init(
        session: URLSession = .shared,
        baseURL: URL = TMDBClient.defaultBaseURL,
        language: String = "en-US",
        apiKey: String,
        maxAttempts: Int = 3,
        retryDelay: TimeInterval = 0.35,
        requestTimeout: TimeInterval = 12,
        responseCache: TMDBResponseCache = TMDBResponseCache(),
        cacheEnabled: Bool = true,
        hedgeDelay: TimeInterval = 1.5,
        overallTimeout: TimeInterval = 10,
        retryAfterCap: TimeInterval = 2,
        networkPathObserver: NetworkPathObserver? = .shared
    ) {
        self.init(
            session: session,
            baseURL: baseURL,
            language: language,
            apiKeyProvider: { apiKey },
            maxAttempts: maxAttempts,
            retryDelay: retryDelay,
            requestTimeout: requestTimeout,
            responseCache: responseCache,
            cacheEnabled: cacheEnabled,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout,
            retryAfterCap: retryAfterCap,
            networkPathObserver: networkPathObserver
        )
    }

    /// Resolves a user-configured TMDB base URL, falling back to the canonical
    /// API endpoint when the setting is empty or malformed.
    public static func resolvedBaseURL(from raw: String?) -> URL {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return defaultBaseURL
        }
        return url
    }

    /// Detects TMDB v4 Read Access Tokens (JWTs) so they can be sent as
    /// `Authorization: Bearer` instead of a v3 `api_key` query parameter.
    static func isV4Token(_ token: String) -> Bool {
        if token.hasPrefix("eyJ") { return true }
        if token.filter({ $0 == "." }).count >= 2 { return true }
        return token.count > 45
    }

    // MARK: - Catalog lists

    public func trending(kind: TitleKind? = nil, page: Int = 1) async throws -> [Title] {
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
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { Self.title(from: $0, defaultKind: kind) }
    }

    public func popular(kind: TitleKind, page: Int = 1) async throws -> [Title] {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/popular",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { Self.title(from: $0, defaultKind: kind) }
    }

    public func topRated(kind: TitleKind, page: Int = 1) async throws -> [Title] {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/top_rated",
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { Self.title(from: $0, defaultKind: kind) }
    }

    public func nowPlaying(kind: TitleKind = .movie, page: Int = 1) async throws -> [Title] {
        let path = kind == .movie ? "movie/now_playing" : "tv/on_the_air"
        let json = try await request(
            path: path,
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        return Self.titles(from: json, defaultKind: kind)
    }

    public func upcoming(kind: TitleKind = .movie, page: Int = 1) async throws -> [Title] {
        let path = kind == .movie ? "movie/upcoming" : "tv/on_the_air"
        let json = try await request(
            path: path,
            queryItems: [URLQueryItem(name: "page", value: String(max(1, page)))]
        )
        return Self.titles(from: json, defaultKind: kind)
    }

    public func discover(kind: TitleKind, genreID: Int, page: Int = 1) async throws -> [Title] {
        let json = try await request(
            path: "discover/\(Self.pathSegment(for: kind))",
            queryItems: [
                URLQueryItem(name: "with_genres", value: String(genreID)),
                URLQueryItem(name: "sort_by", value: "popularity.desc"),
                URLQueryItem(name: "page", value: String(max(1, page)))
            ]
        )
        return Self.titles(from: json, defaultKind: kind)
    }

    /// Fetches any TMDB list endpoint returning a `results` array.
    func listTitles(
        path: String,
        queryItems: [URLQueryItem],
        defaultKind: TitleKind?
    ) async throws -> (titles: [Title], origin: ResponseOrigin) {
        let response = try await requestWithOrigin(path: path, queryItems: queryItems)
        return (Self.titles(from: response.json, defaultKind: defaultKind), response.origin)
    }

    /// Returns cached JSON (fresh first, then stale from disk) without hitting
    /// the network. Used to show cached shelves immediately on Home.
    func cachedJSON(
        path: String,
        queryItems: [URLQueryItem],
        allowStale: Bool = true
    ) async -> [String: Any]? {
        guard cacheEnabled,
              let apiKey = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty else {
            return nil
        }
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isV4 = Self.isV4Token(apiKey)
        let key = Self.cacheKey(
            path: trimmedPath,
            language: language,
            queryItems: queryItems,
            apiKey: apiKey,
            isV4: isV4
        )
        let freshTTL = Self.freshTTL(for: trimmedPath)
        if let fresh = await responseCache.freshData(for: key, maxAge: freshTTL),
           let json = try? Self.decodeJSON(fresh) {
            return json
        }
        guard allowStale,
              let stale = await responseCache.staleData(for: key),
              let json = try? Self.decodeJSON(stale) else {
            return nil
        }
        return json
    }

    public func search(query: String, page: Int = 1) async throws -> [Title] {
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if items[0].value == "" {
            items[0].value = " "
        }
        let json = try await request(path: "search/multi", queryItems: items)
        let results = Self.dictionaryArray(json["results"])
        return results.compactMap { item -> Title? in
            guard let mediaType = item["media_type"] as? String else { return nil }
            switch mediaType {
            case "movie":
                return Self.title(from: item, defaultKind: .movie)
            case "tv":
                return Self.title(from: item, defaultKind: .series)
            default:
                return nil
            }
        }
    }

    // MARK: - Details, episodes, external IDs

    public func titleDetails(tmdbID: Int, kind: TitleKind) async throws -> TitleDetails {
        let json = try await request(
            path: "\(Self.pathSegment(for: kind))/\(tmdbID)",
            queryItems: [
                URLQueryItem(
                    name: "append_to_response",
                    value: "external_ids,credits,videos,images"
                )
            ]
        )

        let externalDict = json["external_ids"] as? [String: Any]
        let imdbID = Self.nonEmptyString(externalDict?["imdb_id"])
            ?? Self.nonEmptyString(json["imdb_id"])

        guard var title = Self.title(from: json, defaultKind: kind, explicitIMDbID: imdbID) else {
            throw TMDBError.invalidResponse
        }

        let cast = Self.castMembers(from: json["credits"])
        let logoPath = Self.bestLogoPath(from: json["images"])
        let videos = Self.titleVideos(from: json["videos"])
        let trailerKey = TrailerPicker.pick(from: videos)?.key
        let seasons = Self.seasonSummaries(from: json["seasons"])
        let directors = Self.directors(from: json)
        let writers = Self.writers(from: json["credits"])
        let collection = Self.collection(from: json["belongs_to_collection"])
        let companies = Self.creditPeople(from: json["production_companies"])
        let countries = Self.namedList(from: json["production_countries"], key: "name")
        let languages = Self.languages(from: json)
        let lastAirDate = Self.nonEmptyString(json["last_air_date"])

        title.logoPath = logoPath
        title.trailerYouTubeKey = trailerKey

        return TitleDetails(
            title: title,
            cast: cast,
            logoPath: logoPath,
            trailerYouTubeKey: trailerKey,
            seasons: seasons,
            directors: directors,
            writers: writers,
            videos: videos,
            collection: collection,
            productionCompanies: companies,
            countries: countries,
            languages: languages,
            lastAirDate: lastAirDate
        )
    }

    public func seasonEpisodes(tmdbID: Int, seasonNumber: Int) async throws -> [Episode] {
        let json = try await request(
            path: "tv/\(tmdbID)/season/\(seasonNumber)",
            queryItems: []
        )
        let episodes = Self.dictionaryArray(json["episodes"])
        let titleID = "tmdb:\(tmdbID)"
        return episodes.compactMap { item -> Episode? in
            guard let episodeNumber = Self.int(item["episode_number"]) else { return nil }
            let name = Self.nonEmptyString(item["name"]) ?? "Episode \(episodeNumber)"
            return Episode(
                titleID: titleID,
                seasonNumber: Self.int(item["season_number"]) ?? seasonNumber,
                episodeNumber: episodeNumber,
                name: name,
                overview: Self.string(item["overview"]) ?? "",
                stillPath: Self.nonEmptyString(item["still_path"]),
                airDate: Self.nonEmptyString(item["air_date"]),
                runtimeMinutes: Self.int(item["runtime"]),
                rating: Self.double(item["vote_average"])
            )
        }
        .sorted { $0.episodeNumber < $1.episodeNumber }
    }

    /// Resolves an IMDb ID (typically from a Stremio Catalog entry) to the
    /// canonical TMDB-anchored Title.
    public func resolveExternalID(imdbID: String) async throws -> Title? {
        let json = try await request(
            path: "find/\(imdbID)",
            queryItems: [URLQueryItem(name: "external_source", value: "imdb_id")]
        )
        if let movie = Self.dictionaryArray(json["movie_results"]).first,
           let title = Self.title(from: movie, defaultKind: .movie, explicitIMDbID: imdbID) {
            return title
        }
        if let tv = Self.dictionaryArray(json["tv_results"]).first,
           let title = Self.title(from: tv, defaultKind: .series, explicitIMDbID: imdbID) {
            return title
        }
        return nil
    }

    // MARK: - Networking

    enum ResponseOrigin: Sendable {
        case freshCache
        case network
        case staleCache
    }

    private enum HostAttemptOutcome: @unchecked Sendable {
        case response(
            hostKey: String,
            statusCode: Int,
            contentType: String?,
            retryAfter: TimeInterval?,
            data: Data
        )
        case failure(hostKey: String, error: Error)
    }

    private enum HostRaceEvent: @unchecked Sendable {
        case attempt(HostAttemptOutcome)
        case hedgeTimer
        case hostChanged
        case deadline
        case cancelled
    }

    private enum ResponseClassification {
        case tmdbJSON([String: Any])
        case notTMDB
    }

    private enum HostRaceOutcome: @unchecked Sendable {
        case success(json: [String: Any], data: Data, hostKey: String)
        case authoritative(status: Int, hostKey: String)
        case retryable(status: Int, retryAfter: TimeInterval?, hostKey: String)
    }

    struct HostCandidate: Sendable {
        let baseURL: URL
        let hostKey: String
    }

    func request(
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> [String: Any] {
        let response = try await requestWithOrigin(path: path, queryItems: queryItems)
        return response.json
    }

    func requestWithOrigin(
        path: String,
        queryItems: [URLQueryItem]
    ) async throws -> (json: [String: Any], origin: ResponseOrigin) {
        guard let apiKey = apiKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty else {
            throw TMDBError.missingAPIKey
        }

        let isV4 = Self.isV4Token(apiKey)
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let configuredBase = baseURL
        let cacheKey = Self.cacheKey(
            path: trimmedPath,
            language: language,
            queryItems: queryItems,
            apiKey: apiKey,
            isV4: isV4
        )
        let freshTTL = Self.freshTTL(for: trimmedPath)

        if cacheEnabled,
           let cachedData = await responseCache.freshData(for: cacheKey, maxAge: freshTTL) {
            if let json = try? Self.decodeJSON(cachedData) {
                return (json, .freshCache)
            }
            await responseCache.removeData(for: cacheKey)
        }

        do {
            let fetched = try await fetchFromNetwork(
                configuredBase: configuredBase,
                path: trimmedPath,
                queryItems: queryItems,
                apiKey: apiKey,
                isV4: isV4
            )
            if cacheEnabled {
                await responseCache.store(fetched.data, for: cacheKey)
            }
            return (fetched.json, .network)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if cacheEnabled,
               Self.canServeStaleCache(for: error),
               let staleData = await responseCache.staleData(for: cacheKey),
               let json = try? Self.decodeJSON(staleData) {
                return (json, .staleCache)
            }
            throw error
        }
    }

    private static func canServeStaleCache(for error: Error) -> Bool {
        if error is URLError { return true }
        guard let tmdbError = error as? TMDBError else { return false }
        switch tmdbError {
        case .unreachable, .invalidResponse, .decodingFailed:
            return true
        case .httpStatus(let code) where code == 429 || (500...599).contains(code):
            // Transient server throttling/outages can fall back to last-good data.
            return true
        default:
            return false
        }
    }

    private func fetchFromNetwork(
        configuredBase: URL,
        path: String,
        queryItems: [URLQueryItem],
        apiKey: String,
        isV4: Bool
    ) async throws -> (json: [String: Any], data: Data) {
        let candidates = Self.candidateHosts(for: configuredBase)
        let attempts = max(1, maxAttempts)
        let deadline = Date().addingTimeInterval(overallTimeout)
        var lastError: Error?

        for attempt in 1...attempts {
            if Task.isCancelled { throw CancellationError() }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0.05 else {
                throw lastError ?? URLError(.timedOut)
            }

            let outcome = try await raceHosts(
                candidates: candidates,
                path: path,
                queryItems: queryItems,
                apiKey: apiKey,
                isV4: isV4,
                deadline: deadline
            )

            switch outcome {
            case .success(let json, let data, _):
                return (json, data)
            case .authoritative(let status, _):
                throw TMDBError.httpStatus(status)
            case .retryable(let status, let retryAfter, _):
                let error = TMDBError.httpStatus(status)
                lastError = error
                guard attempt < attempts else { throw error }
                let delay = retryDelayFor(attempt: attempt, retryAfter: retryAfter)
                let remainingBudget = deadline.timeIntervalSinceNow
                guard delay < remainingBudget - 0.05 else { throw error }
                if delay > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        throw CancellationError()
                    }
                }
                if Task.isCancelled { throw CancellationError() }
            }
        }

        throw lastError ?? TMDBError.invalidResponse
    }

    private func raceHosts(
        candidates: [HostCandidate],
        path: String,
        queryItems: [URLQueryItem],
        apiKey: String,
        isV4: Bool,
        deadline: Date
    ) async throws -> HostRaceOutcome {
        let snapshot = failoverState.snapshot()
        let ordered = Self.orderedCandidates(candidates, rememberedHostKey: snapshot.rememberedHostKey)
        guard let primary = ordered.first else { throw TMDBError.invalidURL }
        let alternate = ordered.count > 1 ? ordered[1] : nil

        var urls: [String: URL] = [:]
        for candidate in ordered {
            urls[candidate.hostKey] = try Self.buildURL(
                baseURL: candidate.baseURL,
                path: path,
                language: language,
                queryItems: queryItems,
                apiKey: apiKey,
                isV4: isV4
            )
        }

        let session = self.session
        let requestTimeout = self.requestTimeout
        let hedgeDelay = self.hedgeDelay
        let failoverState = self.failoverState

        return try await withThrowingTaskGroup(of: HostRaceEvent.self) { group in
            var pendingAttempts: [HostCandidate] = [primary]
            var startedKeys: Set<String> = []
            var activeCount = 0
            var lastError: Error?

            if alternate != nil {
                let hedgeNanoseconds = UInt64(max(0, hedgeDelay) * 1_000_000_000)
                group.addTask {
                    if hedgeNanoseconds > 0 {
                        do {
                            try await Task.sleep(nanoseconds: hedgeNanoseconds)
                        } catch {
                            return .cancelled
                        }
                    }
                    return .hedgeTimer
                }
                let alternateKey = alternate?.hostKey ?? ""
                let primaryKey = primary.hostKey
                let startEpoch = snapshot.epoch
                group.addTask {
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(nanoseconds: 50_000_000)
                        } catch {
                            return .cancelled
                        }
                        let current = failoverState.snapshot()
                        if current.epoch != startEpoch { return .cancelled }
                        if let remembered = current.rememberedHostKey,
                           remembered == alternateKey,
                           remembered != primaryKey {
                            return .hostChanged
                        }
                    }
                    return .cancelled
                }
            }

            let deadlineNanoseconds = UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000)
            group.addTask {
                if deadlineNanoseconds > 0 {
                    do {
                        try await Task.sleep(nanoseconds: deadlineNanoseconds)
                    } catch {
                        return .cancelled
                    }
                }
                return .deadline
            }

            while true {
                while !pendingAttempts.isEmpty {
                    let candidate = pendingAttempts.removeFirst()
                    guard !startedKeys.contains(candidate.hostKey),
                          let url = urls[candidate.hostKey] else { continue }
                    startedKeys.insert(candidate.hostKey)
                    activeCount += 1
                    let timeout = min(requestTimeout, max(0.05, deadline.timeIntervalSinceNow))
                    group.addTask {
                        let outcome = await Self.performHostAttempt(
                            session: session,
                            url: url,
                            hostKey: candidate.hostKey,
                            apiKey: apiKey,
                            isV4: isV4,
                            timeout: timeout
                        )
                        return .attempt(outcome)
                    }
                }

                guard let event = try await group.next() else { break }
                if Task.isCancelled {
                    group.cancelAll()
                    throw CancellationError()
                }

                switch event {
                case .cancelled:
                    continue
                case .deadline:
                    group.cancelAll()
                    if activeCount > 0 || lastError == nil {
                        throw URLError(.timedOut)
                    }
                    throw lastError ?? URLError(.timedOut)
                case .hedgeTimer, .hostChanged:
                    if let alternate, !startedKeys.contains(alternate.hostKey) {
                        pendingAttempts.append(alternate)
                    }
                case .attempt(let outcome):
                    switch outcome {
                    case .failure(let hostKey, let error):
                        if Self.isCancellationError(error) {
                            activeCount -= 1
                            continue
                        }
                        activeCount -= 1
                        failoverState.forget(hostKey: hostKey)
                        lastError = error
                        if hostKey == primary.hostKey,
                           let alternate,
                           !startedKeys.contains(alternate.hostKey) {
                            pendingAttempts.append(alternate)
                            continue
                        }
                        if activeCount == 0 {
                            group.cancelAll()
                            throw error
                        }
                    case .response(let hostKey, let statusCode, let contentType, let retryAfter, let data):
                        activeCount -= 1
                        switch Self.classifyResponse(
                            statusCode: statusCode,
                            contentType: contentType,
                            data: data
                        ) {
                        case .tmdbJSON(let json):
                            failoverState.remember(hostKey: hostKey, epoch: snapshot.epoch)
                            group.cancelAll()
                            if (200...299).contains(statusCode) {
                                return .success(json: json, data: data, hostKey: hostKey)
                            }
                            if Self.isRetryableStatus(statusCode) {
                                return .retryable(status: statusCode, retryAfter: retryAfter, hostKey: hostKey)
                            }
                            return .authoritative(status: statusCode, hostKey: hostKey)
                        case .notTMDB:
                            let error = TMDBError.unreachable(
                                "The server response was not valid TMDB JSON."
                            )
                            failoverState.forget(hostKey: hostKey)
                            lastError = error
                            if hostKey == primary.hostKey,
                               let alternate,
                               !startedKeys.contains(alternate.hostKey) {
                                pendingAttempts.append(alternate)
                                continue
                            }
                            if activeCount <= 0 {
                                group.cancelAll()
                                throw error
                            }
                        }
                    }
                }
            }

            throw lastError ?? URLError(.timedOut)
        }
    }

    private static func performHostAttempt(
        session: URLSession,
        url: URL,
        hostKey: String,
        apiKey: String,
        isV4: Bool,
        timeout: TimeInterval
    ) async -> HostAttemptOutcome {
        if Task.isCancelled {
            return .failure(hostKey: hostKey, error: CancellationError())
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = max(0.05, timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if isV4 {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(
                    hostKey: hostKey,
                    error: TMDBError.unreachable("The server returned a non-HTTP response.")
                )
            }
            return .response(
                hostKey: hostKey,
                statusCode: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                retryAfter: parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After")),
                data: data
            )
        } catch {
            return .failure(hostKey: hostKey, error: error)
        }
    }

    private static func classifyResponse(
        statusCode: Int,
        contentType: String?,
        data: Data
    ) -> ResponseClassification {
        let contentTypeLower = contentType?.lowercased() ?? ""
        if contentTypeLower.contains("html") {
            return .notTMDB
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .notTMDB
        }
        // Reject arbitrary JSON from captive portals or block pages that
        // happen to use the `application/json` content type.
        let tmdbKeys: Set<String> = [
            "status_code", "status_message", "success", "results", "id", "page",
            "total_results", "movie_results", "tv_results", "seasons", "episodes",
            "genres", "keywords", "cast"
        ]
        guard tmdbKeys.contains(where: { object[$0] != nil }) else {
            return .notTMDB
        }
        return .tmdbJSON(object)
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    // MARK: - Host selection helpers

    static func normalizedBaseString(_ url: URL) -> String {
        var value = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value.lowercased()
    }

    static func isDefaultBaseURL(_ url: URL) -> Bool {
        normalizedBaseString(url) == normalizedBaseString(defaultBaseURL)
    }

    static func candidateHosts(for configuredBase: URL) -> [HostCandidate] {
        let urls: [URL]
        if isDefaultBaseURL(configuredBase) {
            urls = [defaultBaseURL, alternateBaseURL]
        } else {
            urls = [configuredBase]
        }
        return urls.map {
            HostCandidate(baseURL: $0, hostKey: normalizedBaseString($0))
        }
    }

    private static func orderedCandidates(
        _ candidates: [HostCandidate],
        rememberedHostKey: String?
    ) -> [HostCandidate] {
        guard candidates.count > 1, let rememberedHostKey else { return candidates }
        guard let rememberedIndex = candidates.firstIndex(where: { $0.hostKey == rememberedHostKey }),
              rememberedIndex != 0 else {
            return candidates
        }
        var reordered = candidates
        let remembered = reordered.remove(at: rememberedIndex)
        reordered.insert(remembered, at: 0)
        return reordered
    }

    private static func buildURL(
        baseURL: URL,
        path: String,
        language: String,
        queryItems: [URLQueryItem],
        apiKey: String,
        isV4: Bool
    ) throws -> URL {
        let trimmedBase = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: "\(trimmedBase)/\(path)") else {
            throw TMDBError.invalidURL
        }
        var items: [URLQueryItem] = []
        if !isV4 {
            items.append(URLQueryItem(name: "api_key", value: apiKey))
        }
        items.append(URLQueryItem(name: "language", value: language))
        items.append(contentsOf: queryItems)
        components.queryItems = items
        guard let url = components.url else {
            throw TMDBError.invalidURL
        }
        return url
    }

    static func freshTTL(for path: String) -> TimeInterval {
        let lowered = path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if lowered.hasPrefix("search/") {
            return 15 * 60
        }
        if lowered.hasPrefix("find/") {
            return 24 * 60 * 60
        }
        let parts = lowered.split(separator: "/")
        if parts.count == 2, (parts[0] == "movie" || parts[0] == "tv"), Int(parts[1]) != nil {
            return 24 * 60 * 60
        }
        if parts.count >= 4, parts[0] == "tv", Int(parts[1]) != nil, parts[2] == "season" {
            return 24 * 60 * 60
        }
        return 6 * 60 * 60
    }

    /// Cache keys are host-independent and include only a SHA-256 digest of
    /// the credential, never the raw API key or bearer token.
    static func cacheKey(
        path: String,
        language: String,
        queryItems: [URLQueryItem],
        apiKey: String,
        isV4: Bool
    ) -> String {
        var allItems = queryItems.filter { $0.name.lowercased() != "api_key" }
        allItems.append(URLQueryItem(name: "language", value: language))
        let canonicalQuery = allItems
            .map { "\($0.name)=\($0.value ?? "")" }
            .sorted()
            .joined(separator: "&")
        let credential = "\(isV4 ? "bearer" : "v3"):\(apiKey)"
        let credentialDigest = TMDBResponseCache.sha256Hex(credential)
        return "tmdb.v2|\(path)|\(canonicalQuery)|\(credentialDigest)"
    }

    private static func parseRetryAfter(_ raw: String?) -> TimeInterval? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw) {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSinceNow)
        }
        return nil
    }

    private func retryDelayFor(attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let retryAfter {
            return min(max(0, retryAfter), retryAfterCap)
        }
        if abs(retryDelay - 0.35) < 0.0001 {
            return attempt == 1 ? 0.35 : 0.8
        }
        return retryDelay * Double(attempt)
    }

    private static func decodeJSON(_ data: Data) throws -> [String: Any] {
        let decoded: Any
        do {
            decoded = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw TMDBError.decodingFailed("Invalid JSON")
        }
        guard let dictionary = decoded as? [String: Any] else {
            throw TMDBError.invalidResponse
        }
        return dictionary
    }

    private static func isRetryableStatus(_ statusCode: Int) -> Bool {
        switch statusCode {
        case 429, 500, 502, 503, 504:
            return true
        default:
            return false
        }
    }

    static func titles(from json: [String: Any], defaultKind: TitleKind?) -> [Title] {
        dictionaryArray(json["results"]).compactMap {
            title(from: $0, defaultKind: defaultKind)
        }
    }

    // MARK: - Mapping

    static func pathSegment(for kind: TitleKind) -> String {
        kind == .movie ? "movie" : "tv"
    }

    static func title(
        from dict: [String: Any],
        defaultKind: TitleKind?,
        explicitIMDbID: String? = nil
    ) -> Title? {
        guard let tmdbID = int(dict["id"]) else { return nil }

        let kind: TitleKind
        if let mediaType = dict["media_type"] as? String {
            if mediaType == "movie" {
                kind = .movie
            } else if mediaType == "tv" {
                kind = .series
            } else if let defaultKind {
                kind = defaultKind
            } else {
                return nil
            }
        } else if let defaultKind {
            kind = defaultKind
        } else {
            return nil
        }

        let name = nonEmptyString(dict["title"])
            ?? nonEmptyString(dict["name"])
            ?? nonEmptyString(dict["original_title"])
            ?? nonEmptyString(dict["original_name"])
            ?? "Untitled"

        let releaseDate = nonEmptyString(dict["release_date"])
            ?? nonEmptyString(dict["first_air_date"])

        let genres: [String]
        if let genreDicts = dict["genres"] as? [[String: Any]] {
            genres = genreDicts.compactMap { nonEmptyString($0["name"]) }
        } else if let genreNames = dict["genres"] as? [String] {
            genres = genreNames
        } else {
            genres = []
        }

        var runtime = int(dict["runtime"])
        if runtime == nil, let runtimes = dict["episode_run_time"] as? [Any] {
            runtime = runtimes.compactMap { int($0) }.first
        }

        let externalDict = dict["external_ids"] as? [String: Any]
        let imdbID = explicitIMDbID
            ?? nonEmptyString(externalDict?["imdb_id"])
            ?? nonEmptyString(dict["imdb_id"])

        return Title(
            tmdbID: tmdbID,
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: name,
            kind: kind,
            overview: string(dict["overview"]) ?? "",
            posterPath: nonEmptyString(dict["poster_path"]),
            backdropPath: nonEmptyString(dict["backdrop_path"]),
            releaseDate: releaseDate,
            genres: genres,
            runtimeMinutes: runtime,
            rating: double(dict["vote_average"]),
            numberOfSeasons: int(dict["number_of_seasons"])
        )
    }

    private static func castMembers(from value: Any?) -> [CastMember] {
        guard let credits = value as? [String: Any] else { return [] }
        let cast = dictionaryArray(credits["cast"])
        return cast.compactMap { member -> CastMember? in
            guard let name = nonEmptyString(member["name"]) else { return nil }
            return CastMember(
                id: int(member["id"]) ?? 0,
                name: name,
                character: nonEmptyString(member["character"]),
                profilePath: nonEmptyString(member["profile_path"]),
                order: int(member["order"]) ?? int(member["cast_id"])
            )
        }
        .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
    }

    private static func bestLogoPath(from value: Any?) -> String? {
        guard let images = value as? [String: Any] else { return nil }
        let logos = dictionaryArray(images["logos"])
        guard !logos.isEmpty else { return nil }

        func score(_ logo: [String: Any]) -> Int {
            let language = (logo["iso_639_1"] as? String)?.lowercased()
            var score = 0
            if language == "en" { score += 100 }
            else if language == nil || language == "xx" { score += 60 }
            if let width = int(logo["width"]), let height = int(logo["height"]), height > 0 {
                score += min(40, width / max(1, height) * 10)
            }
            if double(logo["vote_average"]) ?? 0 > 5 { score += 10 }
            return score
        }

        let sorted = logos.enumerated().sorted { lhs, rhs in
            let ls = score(lhs.element)
            let rs = score(rhs.element)
            if ls != rs { return ls > rs }
            return lhs.offset < rhs.offset
        }
        return sorted.lazy.compactMap { nonEmptyString($0.element["file_path"]) }.first
    }

    private static func titleVideos(from value: Any?) -> [TitleVideo] {
        guard let videos = value as? [String: Any] else { return [] }
        return dictionaryArray(videos["results"]).compactMap { video in
            guard let key = nonEmptyString(video["key"]),
                  let site = nonEmptyString(video["site"]),
                  let type = nonEmptyString(video["type"]) else { return nil }
            return TitleVideo(
                key: key,
                name: nonEmptyString(video["name"]),
                site: site,
                type: type,
                official: (video["official"] as? Bool) ?? false,
                publishedAt: nonEmptyString(video["published_at"])
            )
        }
    }

    private static func directors(from json: [String: Any]) -> [CreditPerson] {
        var people: [CreditPerson] = []
        for creator in dictionaryArray(json["created_by"]) {
            guard let name = nonEmptyString(creator["name"]) else { continue }
            people.append(CreditPerson(id: int(creator["id"]), name: name))
        }
        if people.isEmpty,
           let credits = json["credits"] as? [String: Any] {
            for member in dictionaryArray(credits["crew"])
            where (member["job"] as? String)?.caseInsensitiveCompare("Director") == .orderedSame {
                guard let name = nonEmptyString(member["name"]) else { continue }
                people.append(CreditPerson(id: int(member["id"]), name: name))
            }
        }
        return uniqueCredits(people)
    }

    private static func writers(from value: Any?) -> [CreditPerson] {
        guard let credits = value as? [String: Any] else { return [] }
        let jobs = ["writer", "screenplay", "story", "teleplay", "creator"]
        let people = dictionaryArray(credits["crew"]).compactMap { member -> CreditPerson? in
            guard let job = (member["job"] as? String)?.lowercased(), jobs.contains(job),
                  let name = nonEmptyString(member["name"]) else { return nil }
            return CreditPerson(id: int(member["id"]), name: name)
        }
        return uniqueCredits(people)
    }

    private static func uniqueCredits(_ people: [CreditPerson]) -> [CreditPerson] {
        var seen = Set<String>()
        return people.filter { seen.insert($0.name.lowercased()).inserted }
    }

    private static func collection(from value: Any?) -> TitleCollection? {
        guard let dictionary = value as? [String: Any],
              let id = int(dictionary["id"]),
              let name = nonEmptyString(dictionary["name"]) else { return nil }
        return TitleCollection(id: id, name: name)
    }

    private static func creditPeople(from value: Any?) -> [CreditPerson] {
        dictionaryArray(value).compactMap { item in
            guard let name = nonEmptyString(item["name"]) else { return nil }
            return CreditPerson(id: int(item["id"]), name: name)
        }
    }

    private static func namedList(from value: Any?, key: String) -> [String] {
        dictionaryArray(value).compactMap { nonEmptyString($0[key]) }
    }

    private static func languages(from json: [String: Any]) -> [String] {
        let names = dictionaryArray(json["spoken_languages"]).compactMap { language -> String? in
            nonEmptyString(language["english_name"])
                ?? nonEmptyString(language["name"])
        }
        if !names.isEmpty { return names }
        if let code = nonEmptyString(json["original_language"]) {
            let locale = Locale(identifier: "en_US")
            if let name = locale.localizedString(forLanguageCode: code), !name.isEmpty {
                return [name.capitalized]
            }
            return [code.uppercased()]
        }
        return []
    }

    private static func seasonSummaries(from value: Any?) -> [SeasonSummary] {
        let seasons = dictionaryArray(value)
        return seasons.compactMap { season -> SeasonSummary? in
            guard let number = int(season["season_number"]) else { return nil }
            return SeasonSummary(
                seasonNumber: number,
                name: nonEmptyString(season["name"]) ?? "Season \(number)",
                overview: string(season["overview"]) ?? "",
                posterPath: nonEmptyString(season["poster_path"]),
                airDate: nonEmptyString(season["air_date"]),
                episodeCount: int(season["episode_count"])
            )
        }
        .sorted { $0.seasonNumber < $1.seasonNumber }
    }

    // MARK: - JSON helpers

    static func dictionaryArray(_ value: Any?) -> [[String: Any]] {
        (value as? [[String: Any]]) ?? []
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func string(_ value: Any?) -> String? {
        value as? String
    }

    static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}
