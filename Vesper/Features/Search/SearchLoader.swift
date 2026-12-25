import Foundation
import Observation

/// Testable search pipeline for `SearchView`.
///
/// TMDB starts immediately. If TMDB has not answered after `cinemetaDelay`,
/// Cinemeta is queried in parallel so results appear quickly even when both
/// TMDB hosts hang. Whichever source answers first is shown and a later TMDB
/// answer upgrades the Cinemeta results for the same query. Every search owns
/// a generation token so a slower, older query can never overwrite a newer one.
@MainActor
@Observable
final class SearchLoader {
    typealias SearchOperation = @Sendable (String) async throws -> [Title]
    /// Titles that are already in the app (Blender Studio), found even with
    /// no key and no internet answer.
    typealias LocalSearchOperation = @Sendable (String) -> [Title]

    private enum Source {
        case tmdb
        case cinemeta
    }

    private enum Event: @unchecked Sendable {
        case tmdb(Result<[Title], Error>)
        case cinemeta(Result<[Title], Error>)
    }

    private(set) var results: [Title] = []
    private(set) var isSearching = false
    private(set) var errorMessage: String?
    private(set) var isShowingCinemeta = false
    /// True when the last failure looks like the device has no internet.
    private(set) var failureIsOffline = false
    /// True when TMDB did not answer and Cinemeta was used instead, so an
    /// empty answer is "TMDB unreachable", not "nothing found".
    private(set) var tmdbUnavailable = false
    /// True once at least one source has answered the current query, even when
    /// that answer was an empty result list.
    private(set) var hasCompleted = false
    private(set) var completedQuery = ""
    private(set) var lastQuery = ""

    @ObservationIgnored private let tmdbKeyProvider: () -> String
    @ObservationIgnored private let tmdbSearch: SearchOperation
    @ObservationIgnored private let cinemetaSearch: SearchOperation
    @ObservationIgnored private let localSearch: LocalSearchOperation
    @ObservationIgnored private let debounceDelay: TimeInterval
    @ObservationIgnored private let cinemetaDelay: TimeInterval

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        tmdbKeyProvider: @escaping () -> String,
        tmdbSearch: @escaping SearchOperation,
        cinemetaSearch: @escaping SearchOperation,
        debounceDelay: TimeInterval = 0.35,
        cinemetaDelay: TimeInterval = 1.0,
        localSearch: @escaping LocalSearchOperation = { _ in [] }
    ) {
        self.tmdbKeyProvider = tmdbKeyProvider
        self.tmdbSearch = tmdbSearch
        self.cinemetaSearch = cinemetaSearch
        self.localSearch = localSearch
        self.debounceDelay = max(0, debounceDelay)
        self.cinemetaDelay = max(0, cinemetaDelay)
    }

    /// Called whenever the text field changes. Live typing is debounced; the
    /// same query keeps its existing results on screen until the refresh ends.
    func queryChanged(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        lastQuery = trimmed
        let keepExisting = completedQuery == trimmed
        startSearch(trimmed, debounce: debounceDelay, keepExistingResults: keepExisting)
    }

    /// Called on keyboard submit and Retry: searches immediately.
    func submit(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        lastQuery = trimmed
        startSearch(trimmed, debounce: 0, keepExistingResults: false)
    }

    func retry() {
        guard !lastQuery.isEmpty else { return }
        startSearch(lastQuery, debounce: 0, keepExistingResults: false)
    }

    func clear() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        lastQuery = ""
        results = []
        isSearching = false
        errorMessage = nil
        isShowingCinemeta = false
        failureIsOffline = false
        tmdbUnavailable = false
        hasCompleted = false
        completedQuery = ""
    }

    /// Cancels any in-flight search and clears the loading flag.
    func cancel() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    // MARK: - Execution

    private func startSearch(_ query: String, debounce: TimeInterval, keepExistingResults: Bool) {
        generation += 1
        let gen = generation
        searchTask?.cancel()

        let hasKey = !tmdbKeyProvider()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        if !keepExistingResults {
            results = []
            isShowingCinemeta = false
            hasCompleted = false
            completedQuery = ""
        }
        errorMessage = nil
        failureIsOffline = false
        tmdbUnavailable = false
        isSearching = true

        searchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performSearch(
                query: query,
                generation: gen,
                hasKey: hasKey,
                debounce: debounce
            )
        }
    }

    private func performSearch(
        query: String,
        generation gen: Int,
        hasKey: Bool,
        debounce: TimeInterval
    ) async {
        defer {
            if gen == generation {
                isSearching = false
            }
        }

        if debounce > 0 {
            do {
                try await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            } catch {
                return
            }
        }
        guard gen == generation, !Task.isCancelled else { return }

        if hasKey {
            await searchTMDB(query: query, generation: gen)
        } else {
            await searchCinemetaOnly(query: query, generation: gen)
        }
    }

    private func searchCinemetaOnly(query: String, generation gen: Int) async {
        let operation = cinemetaSearch
        do {
            let titles = try await operation(query)
            guard gen == generation, !Task.isCancelled else { return }
            applyResults(titles, source: .cinemeta, query: query, generation: gen)
        } catch {
            guard gen == generation, !Task.isCancelled else { return }
            if applyLocalResults(query: query, generation: gen) { return }
            applyError(
                "Cinemeta search failed: \(error.localizedDescription)",
                query: query,
                generation: gen,
                offline: Self.looksOffline(error)
            )
        }
    }

    private func searchTMDB(query: String, generation gen: Int) async {
        let tmdb = tmdbSearch
        let cinemeta = cinemetaSearch
        let hedgeDelay = cinemetaDelay

        await withTaskGroup(of: Event?.self) { group in
            group.addTask {
                do {
                    return .tmdb(.success(try await tmdb(query)))
                } catch {
                    return .tmdb(.failure(error))
                }
            }
            group.addTask {
                if hedgeDelay > 0 {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(hedgeDelay * 1_000_000_000))
                    } catch {
                        return nil
                    }
                }
                do {
                    return .cinemeta(.success(try await cinemeta(query)))
                } catch {
                    return .cinemeta(.failure(error))
                }
            }

            var tmdbFinished = false
            var cinemetaFinished = false
            var tmdbFailure: Error?
            var cinemetaFailure: Error?
            var tmdbOffline = false
            var cinemetaOffline = false
            var cinemetaDelivered = false

            while let next = await group.next() {
                guard await self.isCurrent(gen) else {
                    group.cancelAll()
                    return
                }
                guard let event = next else { continue }

                switch event {
                case .tmdb(let result):
                    tmdbFinished = true
                    switch result {
                    case .success(let titles):
                        // TMDB is authoritative for this query (even when the
                        // result list is empty) and replaces any Cinemeta rows.
                        group.cancelAll()
                        await self.applyResults(titles, source: .tmdb, query: query, generation: gen)
                        return
                    case .failure(let error):
                        tmdbFailure = error
                        tmdbOffline = Self.looksOffline(error)
                    }
                case .cinemeta(let result):
                    cinemetaFinished = true
                    switch result {
                    case .success(let titles):
                        cinemetaDelivered = true
                        await self.applyResults(titles, source: .cinemeta, query: query, generation: gen)
                    case .failure(let error):
                        cinemetaFailure = error
                        cinemetaOffline = Self.looksOffline(error)
                    }
                }

                if tmdbFinished && cinemetaFinished {
                    break
                }
            }

            guard await self.isCurrent(gen), !Task.isCancelled else { return }
            if !cinemetaDelivered {
                if await self.applyLocalResults(query: query, generation: gen) { return }
                let tmdbMessage = tmdbFailure?.localizedDescription ?? "TMDB search failed."
                let cinemetaMessage = cinemetaFailure?.localizedDescription ?? "Cinemeta search failed."
                await self.applyError(
                    "TMDB search failed: \(tmdbMessage) Cinemeta fallback failed: \(cinemetaMessage)",
                    query: query,
                    generation: gen,
                    offline: tmdbOffline || cinemetaOffline
                )
            } else {
                await self.markCompleted(
                    query: query,
                    generation: gen,
                    tmdbFailed: tmdbFailure != nil
                )
            }
        }
    }

    // MARK: - State updates (main actor)

    private func isCurrent(_ gen: Int) -> Bool {
        gen == generation && !Task.isCancelled
    }

    private func applyResults(
        _ titles: [Title],
        source: Source,
        query: String,
        generation gen: Int
    ) {
        guard gen == generation else { return }
        results = mergeLocal(localSearch(query), with: titles)
        isShowingCinemeta = source == .cinemeta
        hasCompleted = true
        completedQuery = query
        errorMessage = nil
        failureIsOffline = false
        tmdbUnavailable = false
    }

    /// The built-in catalogue answers even when the remote sources failed.
    private func applyLocalResults(query: String, generation gen: Int) -> Bool {
        guard gen == generation else { return false }
        let local = localSearch(query)
        guard !local.isEmpty else { return false }
        results = local
        isShowingCinemeta = false
        hasCompleted = true
        completedQuery = query
        errorMessage = nil
        failureIsOffline = false
        tmdbUnavailable = false
        return true
    }

    private func mergeLocal(_ local: [Title], with remote: [Title]) -> [Title] {
        guard !local.isEmpty else { return remote }
        return local + remote.filter { candidate in
            !local.contains { builtIn in
                Self.sameTitle(builtIn, candidate)
            }
        }
    }

    private static func sameTitle(_ lhs: Title, _ rhs: Title) -> Bool {
        if lhs.tmdbID > 0, rhs.tmdbID > 0, lhs.tmdbID == rhs.tmdbID { return true }
        if let left = lhs.externalIDs.imdbID, let right = rhs.externalIDs.imdbID,
           !left.isEmpty, left.caseInsensitiveCompare(right) == .orderedSame {
            return true
        }
        return lhs.id == rhs.id
    }

    private func markCompleted(query: String, generation gen: Int, tmdbFailed: Bool) {
        guard gen == generation else { return }
        hasCompleted = true
        completedQuery = query
        tmdbUnavailable = tmdbFailed
    }

    private func applyError(
        _ message: String,
        query: String,
        generation gen: Int,
        offline: Bool
    ) {
        guard gen == generation else { return }
        results = []
        isShowingCinemeta = false
        hasCompleted = true
        completedQuery = query
        errorMessage = message
        failureIsOffline = offline
        tmdbUnavailable = false
    }

    /// Best-effort check for a missing connection across URLSession and
    /// wrapped TMDB errors.
    static func looksOffline(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost,
                 .dataNotAllowed, .internationalRoamingOff:
                return true
            default:
                break
            }
        }
        let text = error.localizedDescription.lowercased()
        return text.contains("not connected to the internet")
            || text.contains("internet connection appears to be offline")
            || text.contains("network connection was lost")
            || text.contains("offline")
    }
}
