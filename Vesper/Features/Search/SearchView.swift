import SwiftUI

enum SearchFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case movies
    case series

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .movies: return "Movies"
        case .series: return "Series"
        }
    }

    func matches(_ title: Title) -> Bool {
        switch self {
        case .all: return true
        case .movies: return title.kind == .movie
        case .series: return title.kind == .series
        }
    }
}

private struct StremioSearchHit: Identifiable, Hashable {
    let id: String
    let addonName: String
    let type: String
    let preview: StremioMetaPreview
}

private struct SearchTaskKey: Equatable {
    let query: String
    let apiKey: String
    let baseURL: String
    let nonce: Int
}

struct SearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var query = ""
    @State private var filter: SearchFilter = .all
    @State private var results: [Title] = []
    @State private var stremioHits: [StremioSearchHit] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var usingCinemetaFallback = false
    @State private var searchNonce = 0
    @State private var alertMessage: String?

    private var tmdbKey: String {
        container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var taskKey: SearchTaskKey {
        SearchTaskKey(
            query: query,
            apiKey: tmdbKey,
            baseURL: container.profileManager.settings.tmdbBaseURL,
            nonce: searchNonce
        )
    }

    private var filteredResults: [Title] {
        results.filter { filter.matches($0) }
    }

    private var filteredStremioHits: [StremioSearchHit] {
        stremioHits.filter { hit in
            switch filter {
            case .all: return true
            case .movies: return hit.type == "movie"
            case .series: return hit.type == "series"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                searchField

                Picker("Filter", selection: $filter) {
                    ForEach(SearchFilter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                .tint(VesperTheme.accent)

                if !tmdbKey.isEmpty {
                    Text("Searching TMDB Titles")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                } else if !trimmedQuery.isEmpty {
                    Text("TMDB API key not set — searching Cinemeta catalog.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }

                if usingCinemetaFallback {
                    VesperMessageBanner(
                        tone: .warning,
                        message: "TMDB unreachable — showing Cinemeta catalog",
                        actionTitle: "Retry",
                        action: { searchNonce += 1 }
                    )
                }

                if let errorMessage {
                    VesperMessageBanner(
                        tone: .error,
                        message: errorMessage,
                        actionTitle: "Retry",
                        action: { searchNonce += 1 }
                    )
                }

                if trimmedQuery.isEmpty {
                    VesperEmptyState(
                        systemImage: "magnifyingglass",
                        title: "Search for a Title",
                        message: tmdbKey.isEmpty
                            ? "Add your free TMDB API key in Settings to search all movies and series, or type a query to search installed Stremio Catalog Addons."
                            : "Find movies and series by name. Results open the Title detail page with Seasons & Episodes and Streams."
                    )
                } else if isSearching && results.isEmpty && stremioHits.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().tint(VesperTheme.accent)
                        Text("Searching…")
                            .font(VesperFont.callout)
                            .foregroundStyle(VesperTheme.textSecondary)
                    }
                    .padding(.vertical, 24)
                } else if !tmdbKey.isEmpty || usingCinemetaFallback {
                    if filteredResults.isEmpty && !isSearching {
                        VesperEmptyState(
                            systemImage: "film",
                            title: "No Titles found",
                            message: filter == .all
                                ? "No results for “\(trimmedQuery)”. Try a different spelling or another Title name."
                                : "No \(filter.title) matched “\(trimmedQuery)”. Switch the filter to All to see every result."
                        )
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)],
                            alignment: .leading,
                            spacing: 24
                        ) {
                            ForEach(filteredResults) { title in
                                Button {
                                    router.push(title)
                                } label: {
                                    TitlePosterCard(title: title)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    stremioResultsSection
                }
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: taskKey) {
            await performSearch()
        }
        .alert(
            "Stremio Catalog Title",
            isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )
        ) {
            Button("Open Settings") {
                alertMessage = nil
                router.open(.settings)
            }
            Button("OK", role: .cancel) {
                alertMessage = nil
            }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VesperTheme.textTertiary)

            TextField("Search movies and series", text: $query)
                .font(VesperFont.body)
                .foregroundStyle(VesperTheme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(VesperTheme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var stremioResultsSection: some View {
        if filteredStremioHits.isEmpty && !isSearching {
            VesperEmptyState(
                systemImage: "square.stack.3d.up",
                title: "No Stremio Catalog results",
                message: stremioHits.isEmpty
                    ? "No installed Stremio Catalog Addon returned results for “\(trimmedQuery)”. Install a Catalog Addon in Sources or add a TMDB API key in Settings."
                    : "No \(filter.title) matched “\(trimmedQuery)” in your Stremio Catalog Addons.",
                actionTitle: "Open Sources",
                action: { router.open(.sources) }
            )
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)],
                alignment: .leading,
                spacing: 24
            ) {
                ForEach(filteredStremioHits) { hit in
                    Button {
                        alertMessage = "Add your free TMDB API key in Settings to resolve Stremio Catalog entries into canonical TMDB Titles and open their detail page."
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            AsyncPosterImage(url: hit.preview.poster, cornerRadius: 12)
                            Text(hit.preview.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(VesperTheme.textPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(hit.addonName)
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Search execution

    private func performSearch() async {
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            results = []
            stremioHits = []
            errorMessage = nil
            usingCinemetaFallback = false
            isSearching = false
            return
        }

        // Debounce live typing.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }

        isSearching = true
        errorMessage = nil

        if !tmdbKey.isEmpty {
            let client = container.tmdbClient
            do {
                let found = try await client.search(query: raw)
                guard !Task.isCancelled else { return }
                results = found
                stremioHits = []
                usingCinemetaFallback = false
            } catch {
                guard !Task.isCancelled else { return }
                do {
                    let fallback = try await container.cinemetaClient.search(query: raw)
                    guard !Task.isCancelled else { return }
                    results = fallback
                    stremioHits = []
                    usingCinemetaFallback = true
                    errorMessage = nil
                } catch let fallbackError {
                    guard !Task.isCancelled else { return }
                    results = []
                    stremioHits = []
                    usingCinemetaFallback = false
                    errorMessage = "TMDB search failed: \(error.localizedDescription) Cinemeta fallback failed: \(fallbackError.localizedDescription)"
                }
            }
        } else {
            do {
                let fallback = try await container.cinemetaClient.search(query: raw)
                guard !Task.isCancelled else { return }
                results = fallback
                stremioHits = []
                usingCinemetaFallback = true
                errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                let hits = await searchStremioCatalogs(query: raw)
                guard !Task.isCancelled else { return }
                stremioHits = hits
                usingCinemetaFallback = false
                errorMessage = "Cinemeta search failed: \(error.localizedDescription)"
            }
        }

        isSearching = false
    }

    private func searchStremioCatalogs(query: String) async -> [StremioSearchHit] {
        let addons = container.profileManager.addons.filter { addon in
            addon.isEnabled && !addon.catalogs.isEmpty
        }
        guard !addons.isEmpty else { return [] }

        let client = container.stremioClient
        var requests: [(addon: Addon, catalog: AddonCatalog)] = []
        for addon in addons {
            for catalog in addon.catalogs where catalog.type == "movie" || catalog.type == "series" {
                requests.append((addon, catalog))
            }
        }
        requests = Array(requests.prefix(10))
        guard !requests.isEmpty else { return [] }

        let collected = await withTaskGroup(of: (Int, [StremioSearchHit]).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask {
                    let items = (try? await client.fetchCatalog(
                        addon: request.addon,
                        type: request.catalog.type,
                        catalogID: request.catalog.id,
                        extra: ["search": query]
                    )) ?? []
                    let hits = items.suffix(40).map { preview in
                        StremioSearchHit(
                            id: "\(request.addon.id)|\(request.catalog.type)|\(request.catalog.id)|\(preview.id)",
                            addonName: request.addon.name,
                            type: request.catalog.type,
                            preview: preview
                        )
                    }
                    return (index, Array(hits))
                }
            }
            var results: [(Int, [StremioSearchHit])] = []
            for await result in group {
                results.append(result)
            }
            return results
        }

        var seen = Set<String>()
        var merged: [StremioSearchHit] = []
        for hit in collected.sorted(by: { $0.0 < $1.0 }).flatMap({ $0.1 }) {
            let key = "\(hit.preview.id)|\(hit.type)"
            if seen.insert(key).inserted {
                merged.append(hit)
            }
        }
        return merged
    }
}
