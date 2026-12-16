import Foundation
import Observation

enum HomeShelfSource: String, Sendable, Equatable {
    case tmdb
    case cinemeta
}

struct HomeShelf: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let kind: TitleKind
    let source: HomeShelfSource
    let titles: [Title]
}

struct HomeShelfSlot: Identifiable, Sendable {
    let id: String
    let title: String
    let shelf: HomeShelf?
}

struct HomeShelfDefinition: Identifiable, Sendable {
    let id: String
    let title: String
    let kind: TitleKind
    let tmdbPath: String
    let tmdbQuery: [(String, String)]
    /// Cinemeta's real catalog IDs: `top`, `imdbRating`, or `top` with a
    /// `genre=<Name>` extra. `nil` means Cinemeta has no equivalent shelf.
    let cinemetaCatalogID: String?
    let cinemetaGenre: String?

    var tmdbQueryItems: [URLQueryItem] {
        tmdbQuery.map { URLQueryItem(name: $0.0, value: $0.1) }
    }
}

/// Testable Home feed loader.
///
/// - Cached TMDB shelves are applied first and never blanked while refreshing.
/// - Every shelf loads independently; one failing shelf never discards others.
/// - Cinemeta starts only when TMDB has not delivered within `cinemetaDelay`
///   (or immediately without a TMDB key) and is replaced shelf-by-shelf when
///   TMDB answers later.
/// - `isLoading` is owned by a single generation-tagged task whose `defer`
///   always clears it, so cancellation cannot leave the flag stuck.
@MainActor
@Observable
final class HomeFeedLoader {
    static let definitions: [HomeShelfDefinition] = [
        HomeShelfDefinition(
            id: "trending-movies",
            title: "Trending Movies",
            kind: .movie,
            tmdbPath: "trending/movie/week",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: nil,
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "trending-series",
            title: "Trending Series",
            kind: .series,
            tmdbPath: "trending/tv/week",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: nil,
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "popular-movies",
            title: "Popular Movies",
            kind: .movie,
            tmdbPath: "movie/popular",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: "top",
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "popular-series",
            title: "Popular Series",
            kind: .series,
            tmdbPath: "tv/popular",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: "top",
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "top-rated-movies",
            title: "Top Rated Movies",
            kind: .movie,
            tmdbPath: "movie/top_rated",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: "imdbRating",
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "top-rated-series",
            title: "Top Rated Series",
            kind: .series,
            tmdbPath: "tv/top_rated",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: "imdbRating",
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "in-cinemas",
            title: "In Cinemas",
            kind: .movie,
            tmdbPath: "movie/now_playing",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: nil,
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "upcoming",
            title: "Upcoming",
            kind: .movie,
            tmdbPath: "movie/upcoming",
            tmdbQuery: [("page", "1")],
            cinemetaCatalogID: nil,
            cinemetaGenre: nil
        ),
        HomeShelfDefinition(
            id: "genre-action",
            title: "Action Movies",
            kind: .movie,
            tmdbPath: "discover/movie",
            tmdbQuery: [("with_genres", "28"), ("sort_by", "popularity.desc"), ("page", "1")],
            cinemetaCatalogID: "top",
            cinemetaGenre: "Action"
        ),
        HomeShelfDefinition(
            id: "genre-comedy",
            title: "Comedy Movies",
            kind: .movie,
            tmdbPath: "discover/movie",
            tmdbQuery: [("with_genres", "35"), ("sort_by", "popularity.desc"), ("page", "1")],
            cinemetaCatalogID: "top",
            cinemetaGenre: "Comedy"
        ),
        HomeShelfDefinition(
            id: "genre-scifi",
            title: "Sci-Fi Movies",
            kind: .movie,
            tmdbPath: "discover/movie",
            tmdbQuery: [("with_genres", "878"), ("sort_by", "popularity.desc"), ("page", "1")],
            cinemetaCatalogID: "top",
            cinemetaGenre: "Sci-Fi"
        ),
        HomeShelfDefinition(
            id: "genre-animation",
            title: "Animated Movies",
            kind: .movie,
            tmdbPath: "discover/movie",
            tmdbQuery: [("with_genres", "16"), ("sort_by", "popularity.desc"), ("page", "1")],
            cinemetaCatalogID: "top",
            cinemetaGenre: "Animation"
        )
    ]

    /// Shelves above (or near) the fold. Remaining shelves are loaded lazily
    /// when the view first requests them on appearance.
    static let eagerShelfIDs: [String] = definitions.prefix(4).map(\.id)

    private(set) var shelves: [HomeShelf] = []
    private(set) var heroTitles: [Title] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var lastLoadFailed = false
    /// Incremented for every load generation so SwiftUI `.task(id:)` hooks on
    /// shelf placeholders re-request lazy shelves after a retry.
    private(set) var loadCycle = 0
    private(set) var isUsingTMDB = false

    var isShowingCinemetaFallback: Bool {
        shelves.contains { $0.source == .cinemeta }
    }

    /// Only true when TMDB was actually tried and delivered nothing; without a
    /// key Cinemeta is the normal source and needs no warning.
    var showsTMDBUnreachableBanner: Bool {
        isUsingTMDB && isShowingCinemetaFallback && !shelves.contains { $0.source == .tmdb }
    }

    var shelfSlots: [HomeShelfSlot] {
        Self.definitions.compactMap { definition in
            if !isUsingTMDB && definition.cinemetaCatalogID == nil {
                return nil
            }
            return HomeShelfSlot(
                id: definition.id,
                title: definition.title,
                shelf: shelves.first { $0.id == definition.id }
            )
        }
    }

    @ObservationIgnored private let tmdbClient: TMDBClient
    @ObservationIgnored private let cinemetaClient: CinemetaFallbackClient
    @ObservationIgnored private let tmdbKeyProvider: () -> String
    @ObservationIgnored private let loadKeyProvider: () -> String
    @ObservationIgnored private let cinemetaDelay: TimeInterval
    @ObservationIgnored private let freshnessWindow: TimeInterval
    @ObservationIgnored private let nowProvider: () -> Date
    @ObservationIgnored private let pathObserver: NetworkPathObserver?
    @ObservationIgnored private var observerToken: UUID?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var generationStarted = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var shelfTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var startedShelfIDs: Set<String> = []
    @ObservationIgnored private var activeTMDBCount = 0
    @ObservationIgnored private var activeCinemetaCount = 0
    @ObservationIgnored private var tmdbDeliveredAny = false
    @ObservationIgnored private var cinemetaDeliveredAny = false
    @ObservationIgnored private var cinemetaActive = false
    /// Set when TMDB was unreachable and last-good data stood in for it.
    @ObservationIgnored private var servedStaleCache = false
    /// Hero Titles with logo, genres and IMDb ID, keyed by kind + TMDB ID.
    @ObservationIgnored private var enrichedHeroes: [String: Title] = [:]
    @ObservationIgnored private var heroTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastTMDBErrorMessage: String?
    @ObservationIgnored private var lastCinemetaErrorMessage: String?
    @ObservationIgnored private var lastCompletedAt: Date?
    @ObservationIgnored private var completedLoadKey: String?
    @ObservationIgnored private var runningLoadKey: String?

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        tmdbClient: TMDBClient,
        cinemetaClient: CinemetaFallbackClient,
        tmdbKeyProvider: @escaping () -> String,
        loadKeyProvider: @escaping () -> String,
        cinemetaDelay: TimeInterval = 2.5,
        freshnessWindow: TimeInterval = 6 * 60 * 60,
        nowProvider: @escaping () -> Date = { Date() },
        pathObserver: NetworkPathObserver? = .shared
    ) {
        self.tmdbClient = tmdbClient
        self.cinemetaClient = cinemetaClient
        self.tmdbKeyProvider = tmdbKeyProvider
        self.loadKeyProvider = loadKeyProvider
        self.cinemetaDelay = max(0, cinemetaDelay)
        self.freshnessWindow = max(0, freshnessWindow)
        self.nowProvider = nowProvider
        self.pathObserver = pathObserver

        if let pathObserver {
            observerToken = pathObserver.addObserver { [weak self] isSatisfied in
                Task { @MainActor [weak self] in
                    self?.handlePathChange(isSatisfied: isSatisfied)
                }
            }
        }
    }

    deinit {
        if let pathObserver, let observerToken {
            pathObserver.removeObserver(observerToken)
        }
    }

    // MARK: - Triggers

    /// Called from Home's `.task`. Loads on first appearance, when settings
    /// changed, or when the previous data outlived `freshnessWindow`; returning
    /// to Home while data is fresh does not refetch.
    func loadIfNeeded() async {
        let key = loadKeyProvider()
        if isLoading, runningLoadKey == key {
            await loadTask?.value
            return
        }
        if !isLoading,
           !lastLoadFailed,
           completedLoadKey == key,
           let lastCompletedAt,
           nowProvider().timeIntervalSince(lastCompletedAt) < freshnessWindow {
            return
        }
        await beginLoad(force: completedLoadKey != key, key: key)
    }

    /// Explicit refresh (pull to refresh, Retry button). Keeps existing shelves
    /// on screen while the new generation loads.
    func refresh() async {
        await beginLoad(force: true, key: loadKeyProvider())
    }

    /// Called on network path changes. Retries once when the previous load
    /// failed, is showing Cinemeta, or is stale. Never loops on its own.
    func handlePathChange(isSatisfied: Bool) {
        guard isSatisfied, !isLoading else { return }
        guard lastLoadFailed || isShowingCinemetaFallback || isStale else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.isLoading else { return }
            await self.beginLoad(force: true, key: self.loadKeyProvider())
        }
    }

    /// Called when the scene returns to the foreground. Retries only when the
    /// last load failed, Cinemeta is standing in for TMDB, or data is stale.
    func handleForeground() async {
        guard !isLoading else { return }
        let key = loadKeyProvider()
        if lastLoadFailed || isShowingCinemetaFallback || isStale || completedLoadKey != key {
            await beginLoad(force: true, key: key)
        }
    }

    /// Cancels in-flight work and clears the loading flag immediately.
    func cancel() {
        generation += 1
        generationStarted = false
        loadTask?.cancel()
        loadTask = nil
        for task in shelfTasks.values {
            task.cancel()
        }
        shelfTasks.removeAll()
        activeTMDBCount = 0
        activeCinemetaCount = 0
        isLoading = false
        runningLoadKey = nil
    }

    /// Starts a shelf's request once per load generation. Home calls this from
    /// each shelf slot's `.task(id: loadCycle)` so shelves below the fold are
    /// only fetched when they approach the viewport.
    func loadShelfIfNeeded(id: String) {
        guard generationStarted else { return }
        startShelfIfNeeded(id: id, generation: generation)
    }

    private var isStale: Bool {
        guard let lastCompletedAt else { return true }
        return nowProvider().timeIntervalSince(lastCompletedAt) >= freshnessWindow
    }

    // MARK: - Load lifecycle

    private func beginLoad(force: Bool, key: String) async {
        let keyChanged = completedLoadKey != nil && completedLoadKey != key
        if keyChanged {
            shelves = []
            heroTitles = []
            enrichedHeroes = [:]
        }

        generation += 1
        let gen = generation
        generationStarted = true
        loadCycle += 1
        loadTask?.cancel()
        for task in shelfTasks.values {
            task.cancel()
        }
        shelfTasks.removeAll()
        startedShelfIDs.removeAll()
        activeTMDBCount = 0
        activeCinemetaCount = 0
        tmdbDeliveredAny = false
        cinemetaDeliveredAny = false
        cinemetaActive = false
        servedStaleCache = false
        lastTMDBErrorMessage = nil
        lastCinemetaErrorMessage = nil

        let hasKey = !tmdbKeyProvider()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        isUsingTMDB = hasKey
        runningLoadKey = key
        errorMessage = nil
        isLoading = true

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.coordinateLoad(generation: gen, key: key, hasKey: hasKey)
        }
        loadTask = task
        await task.value
    }

    private func coordinateLoad(generation gen: Int, key: String, hasKey: Bool) async {
        defer {
            if gen == generation {
                finishLoad(key: key, hasKey: hasKey)
            }
        }

        if hasKey {
            await primeFromCache(generation: gen)
            guard gen == generation, !Task.isCancelled else { return }
        }

        if !hasKey {
            activateCinemeta(generation: gen)
        }

        for id in Self.eagerShelfIDs {
            loadShelfIfNeeded(id: id)
        }

        if hasKey {
            let deadline = Date().addingTimeInterval(cinemetaDelay)
            while gen == generation, !Task.isCancelled {
                if tmdbDeliveredAny { break }
                if activeTMDBCount == 0 {
                    activateCinemeta(generation: gen)
                    break
                }
                if Date() >= deadline {
                    activateCinemeta(generation: gen)
                    break
                }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }

        while gen == generation, !Task.isCancelled {
            if activeTMDBCount == 0 && activeCinemetaCount == 0 { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    private func finishLoad(key: String, hasKey: Bool) {
        isLoading = false
        runningLoadKey = nil
        lastCompletedAt = nowProvider()
        completedLoadKey = key
        let anySourceDelivered = hasKey
            ? (tmdbDeliveredAny || cinemetaDeliveredAny)
            : cinemetaDeliveredAny
        lastLoadFailed = !anySourceDelivered || shelves.isEmpty || servedStaleCache
        if shelves.isEmpty {
            let detail = lastTMDBErrorMessage ?? lastCinemetaErrorMessage
            if let detail {
                errorMessage = hasKey
                    ? "TMDB unreachable and Cinemeta fallback failed: \(detail)"
                    : "Cinemeta unreachable: \(detail)"
            } else {
                errorMessage = "Could not load shelves."
            }
        } else {
            errorMessage = nil
            recomputeHero()
        }
    }

    // MARK: - Cache priming

    private func primeFromCache(generation gen: Int) async {
        let tmdbClient = self.tmdbClient
        let definitions = Self.definitions
        await withTaskGroup(of: (HomeShelfDefinition, [Title]).self) { group in
            for definition in definitions {
                let path = definition.tmdbPath
                let items = definition.tmdbQueryItems
                let kind = definition.kind
                group.addTask {
                    guard let json = await tmdbClient.cachedJSON(
                        path: path,
                        queryItems: items,
                        allowStale: true
                    ) else {
                        return (definition, [])
                    }
                    return (definition, TMDBClient.titles(from: json, defaultKind: kind))
                }
            }
            for await (definition, titles) in group {
                guard gen == generation, !Task.isCancelled else { return }
                guard !titles.isEmpty else { continue }
                guard !shelves.contains(where: { $0.id == definition.id }) else { continue }
                applyShelf(definition: definition, titles: titles, source: .tmdb, generation: gen)
            }
        }
    }

    // MARK: - Shelf tasks

    private func startShelfIfNeeded(id: String, generation gen: Int) {
        guard gen == generation, generationStarted,
              !startedShelfIDs.contains(id),
              let definition = Self.definition(id: id) else {
            return
        }
        startedShelfIDs.insert(id)
        if isUsingTMDB {
            startTMDBTask(definition: definition, generation: gen)
            if cinemetaActive, definition.cinemetaCatalogID != nil {
                startCinemetaTask(definition: definition, generation: gen)
            }
        } else if definition.cinemetaCatalogID != nil {
            startCinemetaTask(definition: definition, generation: gen)
        }
    }

    private func activateCinemeta(generation gen: Int) {
        guard gen == generation, !cinemetaActive else { return }
        cinemetaActive = true
        for id in Self.definitions.map(\.id) where startedShelfIDs.contains(id) {
            guard let definition = Self.definition(id: id),
                  definition.cinemetaCatalogID != nil else {
                continue
            }
            startCinemetaTask(definition: definition, generation: gen)
        }
    }

    private func startTMDBTask(definition: HomeShelfDefinition, generation gen: Int) {
        let key = "tmdb:\(definition.id)"
        guard shelfTasks[key] == nil else { return }
        activeTMDBCount += 1
        let tmdbClient = self.tmdbClient
        let path = definition.tmdbPath
        let items = definition.tmdbQueryItems
        let kind = definition.kind
        shelfTasks[key] = Task { @MainActor [weak self] in
            let result: Result<[Title], Error>
            var isStale = false
            do {
                let response = try await tmdbClient.requestWithOrigin(path: path, queryItems: items)
                isStale = response.origin == .staleCache
                result = .success(TMDBClient.titles(from: response.json, defaultKind: kind))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            if isStale, gen == self.generation {
                self.servedStaleCache = true
            }
            self.finishTMDBTask(definition: definition, generation: gen, result: result)
        }
    }

    private func finishTMDBTask(
        definition: HomeShelfDefinition,
        generation gen: Int,
        result: Result<[Title], Error>
    ) {
        guard gen == generation else { return }
        activeTMDBCount = max(0, activeTMDBCount - 1)
        shelfTasks["tmdb:\(definition.id)"] = nil
        switch result {
        case .success(let titles):
            tmdbDeliveredAny = true
            lastTMDBErrorMessage = nil
            if !titles.isEmpty {
                applyShelf(definition: definition, titles: titles, source: .tmdb, generation: gen)
            }
        case .failure(let error):
            guard !Self.isCancellation(error) else { return }
            lastTMDBErrorMessage = error.localizedDescription
            // A single failing shelf can still fall back to Cinemeta on its own.
            if definition.cinemetaCatalogID != nil {
                startCinemetaTask(definition: definition, generation: gen)
            }
        }
    }

    private func startCinemetaTask(definition: HomeShelfDefinition, generation gen: Int) {
        guard let catalogID = definition.cinemetaCatalogID else { return }
        let key = "cinemeta:\(definition.id)"
        guard shelfTasks[key] == nil else { return }
        activeCinemetaCount += 1
        let cinemetaClient = self.cinemetaClient
        let kind = definition.kind
        let genre = definition.cinemetaGenre
        shelfTasks[key] = Task { @MainActor [weak self] in
            let result: Result<[Title], Error>
            do {
                let titles = try await cinemetaClient.catalogTitles(
                    kind: kind,
                    catalogID: catalogID,
                    genre: genre,
                    limit: 20
                )
                result = .success(titles)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.finishCinemetaTask(definition: definition, generation: gen, result: result)
        }
    }

    private func finishCinemetaTask(
        definition: HomeShelfDefinition,
        generation gen: Int,
        result: Result<[Title], Error>
    ) {
        guard gen == generation else { return }
        activeCinemetaCount = max(0, activeCinemetaCount - 1)
        shelfTasks["cinemeta:\(definition.id)"] = nil
        switch result {
        case .success(let titles):
            cinemetaDeliveredAny = true
            guard !titles.isEmpty else { return }
            if shelves.first(where: { $0.id == definition.id })?.source == .tmdb {
                return
            }
            applyShelf(definition: definition, titles: titles, source: .cinemeta, generation: gen)
        case .failure(let error):
            guard !Self.isCancellation(error) else { return }
            lastCinemetaErrorMessage = error.localizedDescription
        }
    }

    // MARK: - State application

    private func applyShelf(
        definition: HomeShelfDefinition,
        titles: [Title],
        source: HomeShelfSource,
        generation gen: Int
    ) {
        guard gen == generation, !titles.isEmpty else { return }
        let shelf = HomeShelf(
            id: definition.id,
            title: definition.title,
            kind: definition.kind,
            source: source,
            titles: titles
        )
        if let index = shelves.firstIndex(where: { $0.id == definition.id }) {
            if shelves[index].source == .tmdb && source == .cinemeta {
                return
            }
            shelves[index] = shelf
        } else {
            let order = Self.orderIndex(of: definition.id)
            let insertAt = shelves.firstIndex { Self.orderIndex(of: $0.id) > order } ?? shelves.endIndex
            shelves.insert(shelf, at: insertAt)
        }
        recomputeHero()
        prefetchImages(for: shelf)
    }

    private func recomputeHero() {
        if let trending = shelves.first(where: { $0.id == "trending-movies" && $0.source == .tmdb }),
           !trending.titles.isEmpty {
            let candidates = trending.titles.filter { $0.backdropPath != nil || $0.posterPath != nil }
            if !candidates.isEmpty {
                setHero(Array(candidates.prefix(5)), enrich: true)
                return
            }
        }
        if let first = shelves.first(where: { !$0.titles.isEmpty }) {
            let withArt = first.titles.filter { $0.backdropPath != nil || $0.posterPath != nil }
            // Trending may still replace this, so enrich only once loading ends.
            setHero(Array((withArt.isEmpty ? first.titles : withArt).prefix(5)), enrich: !isLoading)
        }
    }

    private static func heroKey(_ title: Title) -> String {
        "\(title.kind.rawValue):\(title.tmdbID)"
    }

    private func setHero(_ candidates: [Title], enrich: Bool) {
        let next = candidates.map { enrichedHeroes[Self.heroKey($0)] ?? $0 }
        if next != heroTitles {
            heroTitles = next
        }
        guard enrich, isUsingTMDB else { return }
        for candidate in candidates where candidate.tmdbID > 0 {
            enrichHero(candidate)
        }
    }

    /// List results carry no logo, genres or IMDb ID; fetch them once per Title.
    private func enrichHero(_ title: Title) {
        let key = Self.heroKey(title)
        guard enrichedHeroes[key] == nil, heroTasks[key] == nil else { return }
        let tmdbClient = self.tmdbClient
        heroTasks[key] = Task { @MainActor [weak self] in
            let details = try? await tmdbClient.titleDetails(tmdbID: title.tmdbID, kind: title.kind)
            guard let self else { return }
            self.heroTasks[key] = nil
            guard let details else { return }
            self.enrichedHeroes[key] = details.title
            if let index = self.heroTitles.firstIndex(where: { Self.heroKey($0) == key }) {
                self.heroTitles[index] = details.title
            }
        }
    }

    private func prefetchImages(for shelf: HomeShelf) {
        var urls: [URL] = []
        if shelf.id == "trending-movies" || heroTitles.isEmpty {
            urls.append(contentsOf: heroTitles.prefix(5).compactMap {
                TMDBImageURL.backdrop($0.backdropPath)
            })
        }
        urls.append(contentsOf: shelf.titles.prefix(12).compactMap {
            TMDBImageURL.poster($0.posterPath)
        })
        if !urls.isEmpty {
            VesperImageCache.shared.prefetch(urls: urls)
        }
    }

    // MARK: - Helpers

    static func definition(id: String) -> HomeShelfDefinition? {
        definitions.first { $0.id == id }
    }

    private static func orderIndex(of id: String) -> Int {
        definitions.firstIndex { $0.id == id } ?? Int.max
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}
