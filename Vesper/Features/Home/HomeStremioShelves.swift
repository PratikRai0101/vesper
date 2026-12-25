import Foundation
import Observation

enum StremioResolveOutcome {
    case title(Title)
    case message(String)
}

struct StremioCatalogShelf: Identifiable, Hashable {
    let id: String
    let addonName: String
    let catalogName: String
    let type: String
    let items: [StremioMetaPreview]

    var title: String {
        "\(addonName) · \(catalogName)"
    }
}

/// Loads a few Stremio Catalog Addon shelves for Home and resolves a tapped
/// catalog entry to a canonical Title (TMDB first, Cinemeta fallback).
@MainActor
@Observable
final class HomeStremioLoader {
    private(set) var shelves: [StremioCatalogShelf] = []
    private(set) var isLoading = false

    @ObservationIgnored private var generation = 0

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    func load(addons: [Addon], client: StremioAddonClient) async {
        let enabled = addons.filter { $0.isEnabled && !$0.catalogs.isEmpty }
        guard !enabled.isEmpty else {
            generation += 1
            shelves = []
            isLoading = false
            return
        }

        var requests: [(addon: Addon, catalog: AddonCatalog)] = []
        for addon in enabled {
            for catalog in addon.catalogs where catalog.type == "movie" || catalog.type == "series" {
                requests.append((addon, catalog))
            }
        }
        requests = Array(requests.prefix(6))
        guard !requests.isEmpty else {
            generation += 1
            shelves = []
            isLoading = false
            return
        }

        generation += 1
        let current = generation
        isLoading = true
        let results = await withTaskGroup(of: (Int, StremioCatalogShelf?).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask {
                    guard let items = try? await client.fetchCatalog(
                        addon: request.addon,
                        type: request.catalog.type,
                        catalogID: request.catalog.id
                    ) else {
                        return (index, nil)
                    }
                    let previews = Array(items.prefix(20))
                    guard !previews.isEmpty else { return (index, nil) }
                    let shelf = StremioCatalogShelf(
                        id: "\(request.addon.id)|\(request.catalog.type)|\(request.catalog.id)",
                        addonName: request.addon.name,
                        catalogName: request.catalog.name ?? request.catalog.id,
                        type: request.catalog.type,
                        items: previews
                    )
                    return (index, shelf)
                }
            }
            var collected: [(Int, StremioCatalogShelf?)] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
        guard !Task.isCancelled, current == generation else { return }
        shelves = results
            .sorted { $0.0 < $1.0 }
            .compactMap(\.1)
            .prefix(2)
            .map { $0 }
        isLoading = false
    }

    func resolvePreview(
        _ preview: StremioMetaPreview,
        shelf: StremioCatalogShelf,
        container: AppContainer
    ) async -> StremioResolveOutcome {
        let rawID = preview.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind: TitleKind = shelf.type == "movie" ? .movie : .series
        let settings = container.profileManager.settings
        let hasKey = !settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty

        enum Resolution {
            case imdb(String)
            case tmdb(Int)
        }
        let resolution: Resolution
        if rawID.hasPrefix("tt") {
            resolution = .imdb(rawID)
        } else if let tmdbID = AppContainer.tmdbID(from: rawID) {
            resolution = .tmdb(tmdbID)
        } else {
            return .message(
                "This Stremio Catalog entry (\(rawID)) has no IMDb or TMDB ID, so it cannot be mapped to a canonical Title. Install an Addon whose catalog uses IMDb IDs."
            )
        }

        let tmdbClient = container.tmdbClient
        let cinemetaClient = container.cinemetaClient
        let previewName = preview.name
        let tmdbOperation: @Sendable () async throws -> Title? = {
            guard hasKey else { return nil }
            switch resolution {
            case .imdb(let imdbID):
                return try await tmdbClient.resolveExternalID(imdbID: imdbID)
            case .tmdb(let tmdbID):
                return try await tmdbClient.titleDetails(tmdbID: tmdbID, kind: kind).title
            }
        }
        let cinemetaOperation: @Sendable () async throws -> Title? = {
            switch resolution {
            case .imdb(let imdbID):
                return try await cinemetaClient.titleDetails(imdbID: imdbID, kind: kind)?.title
            case .tmdb(let tmdbID):
                let probe = Title(tmdbID: tmdbID, name: previewName, kind: kind)
                return try await cinemetaClient.titleDetails(matching: probe)?.title
            }
        }
        let resolved = await PreviewTitleResolver.resolve(
            hasTMDBKey: hasKey,
            hedgeDelay: 1.0,
            tmdb: tmdbOperation,
            cinemeta: cinemetaOperation
        )
        guard !Task.isCancelled else { return .message("") }
        if let title = resolved {
            return .title(title)
        }
        return .message(
            hasKey
                ? "TMDB and Cinemeta could not resolve \(previewName). Try again when you are online, or search for it instead."
                : "Cinemeta could not resolve \(previewName). Check your connection, or add your free TMDB API key in Settings."
        )
    }
}
