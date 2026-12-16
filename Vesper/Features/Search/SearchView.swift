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

struct SearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var query = ""
    @State private var filter: SearchFilter = .all

    private var loader: SearchLoader {
        container.searchLoader
    }

    private var tmdbKey: String {
        container.profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchConfigKey: String {
        "\(tmdbKey)|\(container.profileManager.settings.tmdbBaseURL)"
    }

    private var filteredResults: [Title] {
        loader.results.filter { filter.matches($0) }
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

                if !tmdbKey.isEmpty && !loader.isShowingCinemeta {
                    Text("Searching TMDB Titles")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                } else if tmdbKey.isEmpty && !trimmedQuery.isEmpty {
                    Text("TMDB API key not set — searching Cinemeta catalog.")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }

                if !tmdbKey.isEmpty && loader.isShowingCinemeta && !trimmedQuery.isEmpty && loader.results.isEmpty == false {
                    VesperMessageBanner(
                        tone: .warning,
                        message: "TMDB unreachable — showing Cinemeta catalog",
                        actionTitle: "Retry",
                        action: { loader.retry() }
                    )
                }

                if let errorMessage = loader.errorMessage {
                    VesperMessageBanner(
                        tone: .error,
                        message: errorMessage,
                        actionTitle: "Retry",
                        action: { loader.retry() }
                    )
                }

                searchContent
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: query) { _, newValue in
            loader.queryChanged(newValue)
        }
        .task(id: searchConfigKey) {
            // Runs on first appearance and whenever the TMDB key or base URL
            // changes. Clearing on an empty field drops results left over from
            // a previous visit; a non-empty query is searched immediately.
            if trimmedQuery.isEmpty {
                loader.clear()
            } else {
                loader.submit(trimmedQuery)
            }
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
                .onSubmit {
                    loader.submit(trimmedQuery)
                }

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
    private var searchContent: some View {
        if trimmedQuery.isEmpty {
            VesperEmptyState(
                systemImage: "magnifyingglass",
                title: "Search for a Title",
                message: tmdbKey.isEmpty
                    ? "Add your free TMDB API key in Settings to search all movies and series, or type a query to search the Cinemeta catalog."
                    : "Find movies and series by name. Results open the Title detail page with Seasons & Episodes and Streams."
            )
        } else if loader.errorMessage != nil {
            // The error banner above carries the Retry action.
            EmptyView()
        } else if filteredResults.isEmpty {
            if loader.isSearching {
                HStack(spacing: 10) {
                    ProgressView().tint(VesperTheme.accent)
                    Text("Searching…")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                .padding(.vertical, 24)
            } else {
                VesperEmptyState(
                    systemImage: "film",
                    title: "No Titles found",
                    message: filter == .all
                        ? "No results for “\(trimmedQuery)”. Try a different spelling or another Title name."
                        : "No \(filter.title) matched “\(trimmedQuery)”. Switch the filter to All to see every result."
                )
            }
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
    }
}
