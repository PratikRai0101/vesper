import Foundation
import Observation

/// Finds up to three other Titles that can play right now for the "No streams
/// for X yet" page. Finished Downloads come first ("On this iPad"), then
/// Titles whose Sources answer with at least one playable Stream.
@MainActor
@Observable
final class StreamSuggestionsLoader {
    private(set) var items: [PlayableNowItem] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false

    @ObservationIgnored private var generation = 0

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    func load(container: AppContainer, currentTitle: Title) async {
        guard !hasLoaded, !isLoading else { return }
        generation += 1
        let currentGeneration = generation
        isLoading = true
        defer {
            if currentGeneration == generation {
                isLoading = false
                hasLoaded = true
            }
        }

        // 1. Finished Downloads, newest first.
        let finished = container.downloadManager.downloads
            .filter { $0.state == .completed && $0.titleID != currentTitle.id }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
        var downloadTitles: [Title] = []
        for item in finished {
            if Task.isCancelled || currentGeneration != generation { return }
            let resolved = await container.resolveTitleAndEpisode(for: item)
            if !downloadTitles.contains(where: { $0.id == resolved.title.id }) {
                downloadTitles.append(resolved.title)
            }
            if downloadTitles.count == 3 { break }
        }
        if downloadTitles.count >= 3 {
            items = PlayableNowPlanner.plan(
                downloads: downloadTitles,
                available: [],
                excludingTitleID: currentTitle.id
            )
            return
        }

        // 2. Candidates from the Profile and the Catalog Addons.
        var candidates: [Title] = []
        let manager = container.profileManager
        candidates.append(contentsOf: manager.library.map(\.title))
        candidates.append(contentsOf: manager.activeProfileState.watchedTitles)
        candidates.append(contentsOf: await catalogCandidates(container: container))
        candidates.append(contentsOf: container.homeFeedLoader.shelves.flatMap(\.titles))
        if candidates.isEmpty {
            candidates.append(contentsOf: await popularCandidates(container: container))
        }
        guard !Task.isCancelled, currentGeneration == generation else { return }

        var seen = Set<String>([currentTitle.id])
        var ordered: [Title] = []
        for title in candidates {
            let key = title.id
            guard seen.insert(key).inserted else { continue }
            guard !downloadTitles.contains(where: { $0.id == title.id }) else { continue }
            ordered.append(title)
            if ordered.count == 5 { break }
        }
        // Blender Studio films count as candidates too, without crowding out
        // everything else (the planner keeps at most one of the three).
        for title in studioCandidates(container: container) {
            guard ordered.count < 6, seen.insert(title.id).inserted else { continue }
            guard !downloadTitles.contains(where: { $0.id == title.id }) else { continue }
            ordered.append(title)
        }
        guard !ordered.isEmpty else {
            items = PlayableNowPlanner.plan(
                downloads: downloadTitles,
                available: [],
                excludingTitleID: currentTitle.id
            )
            return
        }

        let aggregator = container.streamAggregator
        let counts = await withTaskGroup(of: (Int, Int).self) { group in
            for (index, title) in ordered.enumerated() {
                group.addTask { @MainActor in
                    let count = await Self.playableCount(
                        container: container,
                        title: title,
                        aggregator: aggregator
                    )
                    return (index, count)
                }
            }
            var collected: [(Int, Int)] = []
            for await result in group {
                collected.append(result)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !Task.isCancelled, currentGeneration == generation else { return }
        let available = zip(ordered, counts).map {
            PlayableNowCandidate(title: $0.0, streamCount: $0.1)
        }
        items = PlayableNowPlanner.plan(
            downloads: downloadTitles,
            available: available,
            excludingTitleID: currentTitle.id
        )
    }

    func cancel() {
        generation += 1
        isLoading = false
    }

    private func studioCandidates(container: AppContainer) -> [Title] {
        let manager = container.profileManager
        guard manager.settings.blenderStudioEnabled else { return [] }
        let finished = Set(
            manager.watchProgress
                .filter(\.isCompleted)
                .map(\.target.titleID)
        )
        let all = BlenderStudioCatalog.films.map(BlenderStudioCatalog.title(for:))
        let unfinished = all.filter { !finished.contains($0.id) }
        return Array((unfinished.isEmpty ? all : unfinished).prefix(2))
    }

    private func catalogCandidates(container: AppContainer) async -> [Title] {
        let addons = container.profileManager.addons.filter { $0.isEnabled && !$0.catalogs.isEmpty }
        var titles: [Title] = []
        for addon in addons.prefix(2) {
            for catalog in addon.catalogs where catalog.type == "movie" || catalog.type == "series" {
                guard let previews = try? await container.stremioClient.fetchCatalog(
                    addon: addon,
                    type: catalog.type,
                    catalogID: catalog.id
                ) else { continue }
                titles.append(contentsOf: previews.prefix(8).compactMap { preview in
                    Self.title(from: preview, kind: catalog.type == "series" ? .series : .movie)
                })
                break
            }
        }
        return titles
    }

    private func popularCandidates(container: AppContainer) async -> [Title] {
        let movies = (try? await container.cinemetaClient.topTitles(kind: .movie, limit: 6)) ?? []
        let series = (try? await container.cinemetaClient.topTitles(kind: .series, limit: 6)) ?? []
        return movies + series
    }

    private static func title(from preview: StremioMetaPreview, kind: TitleKind) -> Title {
        let rawID = preview.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let imdbID = rawID.hasPrefix("tt") ? rawID : nil
        let tmdbID = imdbID.map(CinemetaFallbackClient.fallbackTMDBID(for:)) ?? 0
        return Title(
            tmdbID: tmdbID,
            externalIDs: ExternalIDs(imdbID: imdbID),
            name: preview.name,
            kind: kind,
            overview: preview.description ?? "",
            posterPath: preview.poster?.absoluteString,
            backdropPath: preview.background?.absoluteString,
            releaseDate: preview.releaseInfo,
            genres: preview.genres,
            rating: preview.imdbRating,
            logoPath: preview.logo?.absoluteString
        )
    }

    private static func playableCount(
        container: AppContainer,
        title: Title,
        aggregator: StreamAggregator
    ) async -> Int {
        let timeout: TimeInterval = 2.5
        let streams: [Vesper.Stream] = await withTaskGroup(of: [Vesper.Stream]?.self) { group in
            group.addTask {
                var collected: [Vesper.Stream] = []
                for await batch in aggregator.streams(for: title, episode: nil) {
                    collected.append(contentsOf: batch.streams)
                    if batch.isFinal { break }
                }
                return collected
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
        guard !Task.isCancelled, !streams.isEmpty else { return 0 }
        let ranked = container.rankStreams(streams)
        return ranked.filter { $0.isAllowed && !$0.opensWebPage }.count
    }
}
