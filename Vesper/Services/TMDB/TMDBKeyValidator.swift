import Foundation

/// Validates a TMDB API key through the same host failover used by
/// `TMDBClient` (default base URL races `api.themoviedb.org` and
/// `api.tmdb.org`; a custom base URL only contacts that host).
///
/// Network failures and non-TMDB block pages are reported as `.unreachable`
/// rather than an invalid key. Only a genuine TMDB 401 is an invalid key.
enum TMDBKeyValidator {
    static func validate(
        key rawKey: String,
        baseURL: URL,
        session: URLSession = .shared,
        hedgeDelay: TimeInterval = 1.0,
        overallTimeout: TimeInterval = 6.0
    ) async -> TMDBKeyValidation {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .empty }

        let client = TMDBClient(
            session: session,
            baseURL: baseURL,
            apiKey: key,
            maxAttempts: 1,
            retryDelay: 0.05,
            requestTimeout: max(1, overallTimeout),
            responseCache: TMDBResponseCache(diskDirectory: nil),
            cacheEnabled: false,
            hedgeDelay: hedgeDelay,
            overallTimeout: overallTimeout,
            retryAfterCap: 0.1,
            networkPathObserver: nil
        )

        do {
            _ = try await client.trending(kind: .movie, page: 1)
            return .valid
        } catch let error as TMDBError {
            return classify(error)
        } catch is CancellationError {
            return .unreachable("Key validation was cancelled.")
        } catch let error as URLError {
            return .unreachable(error.localizedDescription)
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    static func classify(_ error: TMDBError) -> TMDBKeyValidation {
        switch error {
        case .missingAPIKey:
            return .empty
        case .httpStatus(401):
            return .invalid("TMDB rejected this API key (HTTP 401).")
        case .httpStatus(let code) where code == 429 || (500...599).contains(code):
            return .unreachable("TMDB is temporarily unavailable (HTTP \(code)). Try again later.")
        case .httpStatus(let code):
            return .invalid("TMDB returned HTTP status \(code).")
        case .unreachable(let message):
            return .unreachable(message)
        case .invalidResponse, .decodingFailed, .invalidURL:
            return .unreachable(error.localizedDescription)
        }
    }
}
