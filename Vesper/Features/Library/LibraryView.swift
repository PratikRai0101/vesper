import SwiftUI

enum LibraryFilter: String, CaseIterable, Identifiable, Hashable {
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

enum LibrarySort: String, CaseIterable, Identifiable, Hashable {
    case recentlyAdded
    case titleAZ
    case rating

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recentlyAdded: return "Recently Added"
        case .titleAZ: return "Title A–Z"
        case .rating: return "Rating"
        }
    }

    var systemImage: String {
        switch self {
        case .recentlyAdded: return "clock"
        case .titleAZ: return "textformat.abc"
        case .rating: return "star"
        }
    }
}

struct LibraryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var filter: LibraryFilter = .all
    @State private var sort: LibrarySort = .recentlyAdded

    private var allItems: [LibraryItem] {
        container.profileManager.library
    }

    private var displayedItems: [LibraryItem] {
        let filtered = allItems.filter { filter.matches($0.title) }
        switch sort {
        case .recentlyAdded:
            return filtered.sorted { $0.addedAt > $1.addedAt }
        case .titleAZ:
            return filtered.sorted {
                $0.title.name.localizedCaseInsensitiveCompare($1.title.name) == .orderedAscending
            }
        case .rating:
            return filtered.sorted { lhs, rhs in
                let left = lhs.title.rating ?? -1
                let right = rhs.title.rating ?? -1
                if left != right { return left > right }
                return lhs.title.name.localizedCaseInsensitiveCompare(rhs.title.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                controls

                if displayedItems.isEmpty {
                    if allItems.isEmpty {
                        VesperEmptyState(
                            systemImage: "rectangle.stack",
                            title: "Your Library is empty",
                            message: "Add Titles to your Library from any Title detail page. Each Profile keeps its own Library, Watch Progress, and playback preferences.",
                            actionTitle: "Find Titles in Search",
                            action: { router.open(.search) }
                        )
                        .padding(.top, 24)
                    } else {
                        VesperEmptyState(
                            systemImage: "line.3.horizontal.decrease.circle",
                            title: "No \(filter.title) in your Library",
                            message: "Your Library has \(allItems.count) \(allItems.count == 1 ? "Title" : "Titles") saved. Switch the filter to All to see them.",
                            actionTitle: "Show All",
                            action: { filter = .all }
                        )
                        .padding(.top, 24)
                    }
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)],
                        alignment: .leading,
                        spacing: 24
                    ) {
                        ForEach(displayedItems) { item in
                            Button {
                                router.push(item.title)
                            } label: {
                                TitlePosterCard(title: item.title)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    router.push(item.title)
                                } label: {
                                    Label("Open Title", systemImage: "info.circle")
                                }
                                Button(role: .destructive) {
                                    removeFromLibrary(item)
                                } label: {
                                    Label("Remove from Library", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var controls: some View {
        HStack(alignment: .center, spacing: 12) {
            Picker("Filter", selection: $filter) {
                ForEach(LibraryFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
            .tint(VesperTheme.accent)

            Text("\(displayedItems.count) \(displayedItems.count == 1 ? "Title" : "Titles")")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)

            Spacer(minLength: 8)

            Menu {
                ForEach(LibrarySort.allCases) { option in
                    Button {
                        sort = option
                    } label: {
                        Label(
                            option.title,
                            systemImage: sort == option ? "checkmark" : option.systemImage
                        )
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    Text(sort.title)
                        .font(VesperFont.callout)
                }
                .foregroundStyle(VesperTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VesperTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                )
            }
        }
    }

    private func removeFromLibrary(_ item: LibraryItem) {
        Task {
            try? await container.profileManager.removeFromLibrary(titleID: item.title.id)
        }
    }
}
