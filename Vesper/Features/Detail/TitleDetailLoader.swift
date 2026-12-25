import Foundation
import Observation

/// Testable Title details loader with a bounded Cinemeta fallback.
///
/// - With a TMDB API key, TMDB is queried immediately. If it has not answered
///   after `hedgeDelay`, Cinemeta is queried in parallel. Whichever answers
///   first is shown; a later TMDB answer upgrades Cinemeta details for the same
///   Title.
/// - Cinemeta Titles (negative synthetic `tmdbID` plus an IMDb ID) are first
///   resolved to a canonical TMDB Title via `resolveExternalID` when TMDB is
///   reachable.
/// - Without a key (or without any usable TMDB identity) Cinemeta answers
///   directly.
/// - `isLoadingDetails` is cleared by a generation-checked `defer`, so
///   cancellation or a replacement load can never leave it stuck.
@MainActor
@Observable
final class TitleDetailLoader {
    typealias TMDBDetailsOperation = @Sendable (Int, TitleKind) async throws -> TitleDetails
    typealias TMDBResolveOperation = @Sendable (String) async throws -> Title?
    typealias CinemetaIMDbOperation = @Sendable (String, TitleKind) async throws -> TitleDetails?
    typealias CinemetaMatchingOperation = @Sendable (Title) async throws -> TitleDetails?
    /// Full details kept in the app (Blender Studio), used when TMDB cannot
    /// be asked.
    typealias CatalogDetailsOperation = @Sendable () -> TitleDetails?

    private enum Event: @unchecked Sendable {
        case tmdb(Result<TitleDetails?, Error>)
        case cinemeta(Result<TitleDetails?, Error>)
    }

    private final class SettledFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var settled = false

        var isSettled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return settled
        }

        func markSettled() {
            lock.lock()
            settled = true
            lock.unlock()
        }
    }

    private(set) var details: TitleDetails?
    private(set) var isLoadingDetails = false
    private(set) var usingCinemetaFallback = false
    private(set) var detailsError: String?
    /// Incremented whenever `details` is applied or replaced, so the view can
    /// reload Seasons & Episodes after a Cinemeta → TMDB upgrade.
    private(set) var detailsVersion = 0

    @ObservationIgnored let title: Title
    @ObservationIgnored private let tmdbKeyProvider: @MainActor () -> String
    @ObservationIgnored private let tmdbDetails: TMDBDetailsOperation
    @ObservationIgnored private let tmdbResolveExternalID: TMDBResolveOperation
    @ObservationIgnored private let cinemetaDetailsByIMDb: CinemetaIMDbOperation
    @ObservationIgnored private let cinemetaDetailsMatching: CinemetaMatchingOperation
    @ObservationIgnored private let catalogDetails: CatalogDetailsOperation?
    @ObservationIgnored private let hedgeDelay: TimeInterval

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var hasCatalogDetails = false

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        title: Title,
        tmdbKeyProvider: @escaping @MainActor () -> String,
        tmdbDetails: @escaping TMDBDetailsOperation,
        tmdbResolveExternalID: @escaping TMDBResolveOperation,
        cinemetaDetailsByIMDb: @escaping CinemetaIMDbOperation,
        cinemetaDetailsMatching: @escaping CinemetaMatchingOperation,
        hedgeDelay: TimeInterval = 1.0,
        catalogDetails: CatalogDetailsOperation? = nil
    ) {
        self.title = title
        self.tmdbKeyProvider = tmdbKeyProvider
        self.tmdbDetails = tmdbDetails
        self.tmdbResolveExternalID = tmdbResolveExternalID
        self.cinemetaDetailsByIMDb = cinemetaDetailsByIMDb
        self.cinemetaDetailsMatching = cinemetaDetailsMatching
        self.catalogDetails = catalogDetails
        self.hedgeDelay = max(0, hedgeDelay)
    }

    // MARK: - Triggers

    /// Loads details once. Safe to call on every appearance; existing details
    /// are kept and no second request is started.
    func loadIfNeeded() async {
        guard details == nil else { return }
        if isLoadingDetails, let loadTask {
            await loadTask.value
            return
        }
        await withTaskCancellationHandler {
            await beginLoad()
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    /// Explicit Retry: replaces any in-flight load and keeps existing fallback
    /// details visible until the new answer arrives.
    func reload() async {
        await withTaskCancellationHandler {
            await beginLoad()
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    /// Cancels in-flight work and clears the loading flag immediately.
    func cancel() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        isLoadingDetails = false
    }

    // MARK: - Load lifecycle

    private func beginLoad() async {
        generation += 1
        let gen = generation
        loadTask?.cancel()
        isLoadingDetails = true
        detailsError = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad(generation: gen)
        }
        loadTask = task
        await task.value
    }

    private func performLoad(generation gen: Int) async {
        defer {
            if gen == generation {
                isLoadingDetails = false
                loadTask = nil
            }
        }

        let catalog = catalogDetails?()
        if let catalog, details == nil || hasCatalogDetails {
            applyCatalogDetails(catalog, generation: gen)
        }

        let rawKey = tmdbKeyProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKey = !rawKey.isEmpty
        let rawIMDb = title.externalIDs.imdbID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let imdbID = (rawIMDb?.isEmpty ?? true) ? nil : rawIMDb
        let canUseTMDB = hasKey && (title.tmdbID > 0 || imdbID != nil)

        let cinemetaByIMDb = cinemetaDetailsByIMDb
        let cinemetaMatching = cinemetaDetailsMatching
        let requestedTitle = title
        let cinemetaOperation: @Sendable () async throws -> TitleDetails? = {
            if let imdbID {
                return try await cinemetaByIMDb(imdbID, requestedTitle.kind)
            }
            return try await cinemetaMatching(requestedTitle)
        }

        guard canUseTMDB else {
            // A catalogue film already has its full text, art and facts.
            if catalog != nil { return }
            do {
                let loaded = try await cinemetaOperation()
                guard gen == generation, !Task.isCancelled else { return }
                if let loaded {
                    applyCinemetaDetails(loaded, generation: gen)
                } else {
                    applyError(
                        CinemetaFallbackError.metaUnavailable.localizedDescription,
                        generation: gen
                    )
                }
            } catch {
                guard gen == generation, !Task.isCancelled else { return }
                applyError(error.localizedDescription, generation: gen)
            }
            return
        }

        let tmdbDetails = self.tmdbDetails
        let tmdbResolve = self.tmdbResolveExternalID
        let tmdbID = title.tmdbID
        let kind = title.kind
        let tmdbOperation: @Sendable () async throws -> TitleDetails? = {
            if tmdbID > 0 {
                return try await tmdbDetails(tmdbID, kind)
            }
            guard let imdbID else { return nil }
            guard let resolved = try await tmdbResolve(imdbID), resolved.tmdbID > 0 else {
                return nil
            }
            return try await tmdbDetails(resolved.tmdbID, resolved.kind)
        }

        let settled = SettledFlag()
        let delay = hedgeDelay

        await withTaskGroup(of: Event?.self) { group in
            group.addTask {
                do {
                    return .tmdb(.success(try await tmdbOperation()))
                } catch {
                    return .tmdb(.failure(error))
                }
            }
            group.addTask {
                let deadline = Date().addingTimeInterval(delay)
                while Date() < deadline, !settled.isSettled {
                    do {
                        try await Task.sleep(nanoseconds: 15_000_000)
                    } catch {
                        return nil
                    }
                }
                do {
                    return .cinemeta(.success(try await cinemetaOperation()))
                } catch {
                    return .cinemeta(.failure(error))
                }
            }

            var tmdbFinished = false
            var cinemetaFinished = false
            var tmdbReturnedNil = false
            var tmdbFailure: Error?
            var cinemetaFailure: Error?
            var cinemetaDelivered = false

            while let next = await group.next() {
                if Task.isCancelled || gen != generation {
                    group.cancelAll()
                    return
                }
                guard let event = next else { continue }

                switch event {
                case .tmdb(let result):
                    tmdbFinished = true
                    settled.markSettled()
                    switch result {
                    case .success(let loaded):
                        if let loaded {
                            group.cancelAll()
                            applyTMDBDetails(loaded, generation: gen)
                            return
                        }
                        tmdbReturnedNil = true
                    case .failure(let error):
                        tmdbFailure = error
                    }
                case .cinemeta(let result):
                    cinemetaFinished = true
                    switch result {
                    case .success(let loaded):
                        if let loaded {
                            cinemetaDelivered = true
                            applyCinemetaDetails(loaded, generation: gen)
                        } else {
                            cinemetaFailure = cinemetaFailure ?? CinemetaFallbackError.metaUnavailable
                        }
                    case .failure(let error):
                        cinemetaFailure = error
                    }
                }

                if tmdbFinished && cinemetaFinished {
                    if !cinemetaDelivered {
                        if let tmdbFailure {
                            applyError(tmdbFailure.localizedDescription, generation: gen)
                        } else if tmdbReturnedNil {
                            if let cinemetaFailure {
                                applyError(
                                    "TMDB could not resolve this Title and Cinemeta failed: \(cinemetaFailure.localizedDescription)",
                                    generation: gen
                                )
                            } else {
                                applyError(
                                    "TMDB could not resolve this Title, and Cinemeta had no match.",
                                    generation: gen
                                )
                            }
                        } else if let cinemetaFailure {
                            applyError(cinemetaFailure.localizedDescription, generation: gen)
                        } else {
                            applyError(
                                CinemetaFallbackError.metaUnavailable.localizedDescription,
                                generation: gen
                            )
                        }
                    }
                    break
                }
            }
        }
    }

    // MARK: - State application

    private func applyCatalogDetails(_ loaded: TitleDetails, generation gen: Int) {
        guard gen == generation else { return }
        let changed = details != loaded || usingCinemetaFallback
        details = loaded
        usingCinemetaFallback = false
        hasCatalogDetails = true
        detailsError = nil
        if changed {
            detailsVersion += 1
        }
    }

    private func applyTMDBDetails(_ loaded: TitleDetails, generation gen: Int) {
        guard gen == generation else { return }
        let changed = details != loaded || usingCinemetaFallback
        details = loaded
        usingCinemetaFallback = false
        hasCatalogDetails = false
        detailsError = nil
        if changed {
            detailsVersion += 1
        }
    }

    private func applyCinemetaDetails(_ loaded: TitleDetails, generation gen: Int) {
        guard gen == generation else { return }
        // The built-in catalogue text is fuller than Cinemeta's.
        if hasCatalogDetails { return }
        // Never downgrade details that TMDB already supplied.
        if details != nil, !usingCinemetaFallback { return }

        var mergedTitle = loaded.title
        if title.tmdbID != 0 {
            mergedTitle.tmdbID = title.tmdbID
        }
        let rawIMDb = title.externalIDs.imdbID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if mergedTitle.externalIDs.imdbID == nil,
           let rawIMDb, !rawIMDb.isEmpty {
            mergedTitle.externalIDs.imdbID = rawIMDb
        }
        let merged = TitleDetails(
            title: mergedTitle,
            cast: loaded.cast,
            logoPath: loaded.logoPath,
            trailerYouTubeKey: loaded.trailerYouTubeKey,
            seasons: loaded.seasons,
            directors: loaded.directors,
            writers: loaded.writers,
            videos: loaded.videos,
            collection: loaded.collection,
            productionCompanies: loaded.productionCompanies,
            countries: loaded.countries,
            languages: loaded.languages,
            lastAirDate: loaded.lastAirDate
        )
        let changed = details != merged
        details = merged
        usingCinemetaFallback = true
        detailsError = nil
        if changed {
            detailsVersion += 1
        }
    }

    private func applyError(_ message: String, generation gen: Int) {
        guard gen == generation else { return }
        if hasCatalogDetails {
            usingCinemetaFallback = false
            detailsError = nil
            return
        }
        usingCinemetaFallback = false
        detailsError = message
    }
}
