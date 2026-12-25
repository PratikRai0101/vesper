import Foundation
import Observation

/// Where a full list comes from: the arrow of "More like this", "More from
/// …", or a Home shelf with further pages.
enum MoreListSource: Hashable {
    case moreLike(Title)
    case collection(id: Int, name: String)
    case company(kind: TitleKind, id: Int, name: String)
    case person(kind: TitleKind, id: Int, name: String)
    case personName(kind: TitleKind, name: String)
    case homeShelf(id: String, title: String)

    var heading: String {
        switch self {
        case .moreLike(let title):
            return "More like \(title.name)"
        case .collection(_, let name), .company(_, _, let name), .person(_, _, let name):
            return "More from \(name)"
        case .personName(_, let name):
            return "More from \(name)"
        case .homeShelf(_, let title):
            return title
        }
    }
}

enum MoreListFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case films
    case series
    case under20

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .films: return "Films"
        case .series: return "Series"
        case .under20: return "Under 20 minutes"
        }
    }

    func matches(_ title: Title) -> Bool {
        switch self {
        case .all:
            return true
        case .films:
            return title.kind == .movie
        case .series:
            return title.kind == .series
        case .under20:
            guard let minutes = title.runtimeMinutes else { return false }
            return minutes > 0 && minutes < 20
        }
    }
}

enum MoreListSort: String, CaseIterable, Identifiable, Hashable {
    case closest
    case newest
    case bestRated

    var id: String { rawValue }

    var title: String {
        switch self {
        case .closest: return "Closest first"
        case .newest: return "Newest first"
        case .bestRated: return "Best rated"
        }
    }
}

enum MoreListQuery {
    /// Filters that would be empty are hidden.
    static func availableFilters(for items: [Title]) -> [MoreListFilter] {
        var filters: [MoreListFilter] = [.all]
        if items.contains(where: { $0.kind == .movie }) {
            filters.append(.films)
        }
        if items.contains(where: { $0.kind == .series }) {
            filters.append(.series)
        }
        if items.contains(where: { MoreListFilter.under20.matches($0) }) {
            filters.append(.under20)
        }
        return filters
    }

    static func apply(
        filter: MoreListFilter,
        sort: MoreListSort,
        to items: [Title]
    ) -> [Title] {
        let filtered = items.filter(filter.matches)
        switch sort {
        case .closest:
            return filtered
        case .newest:
            return stableSort(filtered) { lhs, rhs in
                let left = VesperFormat.year(from: lhs.releaseDate) ?? ""
                let right = VesperFormat.year(from: rhs.releaseDate) ?? ""
                if left != right { return left > right }
                return false
            }
        case .bestRated:
            return stableSort(filtered) { lhs, rhs in
                let left = lhs.rating ?? -1
                let right = rhs.rating ?? -1
                if left != right { return left > right }
                return false
            }
        }
    }

    private static func stableSort(
        _ items: [Title],
        by areInIncreasingOrder: (Title, Title) -> Bool
    ) -> [Title] {
        items.enumerated().sorted { lhs, rhs in
            if areInIncreasingOrder(lhs.element, rhs.element) { return true }
            if areInIncreasingOrder(rhs.element, lhs.element) { return false }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

enum MoreListFormatting {
    static func subtitle(for title: Title) -> String {
        var parts: [String] = []
        if let year = VesperFormat.year(from: title.releaseDate) {
            parts.append(year)
        }
        if let runtime = StreamRowText.runtimeLongLabel(title.runtimeMinutes) {
            parts.append(runtime)
        } else if title.kind == .series, let seasons = title.numberOfSeasons, seasons > 0 {
            parts.append(seasons == 1 ? "1 season" : "\(seasons) seasons")
        }
        return parts.joined(separator: " · ")
    }
}

struct MoreListPage: Equatable {
    var titles: [Title]
    var hasMore: Bool

    init(titles: [Title], hasMore: Bool) {
        self.titles = titles
        self.hasMore = hasMore
    }
}

/// Pages a full list in order, de-duplicates Titles, and stops cleanly when
/// pages run out.
@MainActor
@Observable
final class MoreListLoader {
    typealias PageLoader = @MainActor (Int) async throws -> MoreListPage

    let source: MoreListSource
    private(set) var items: [Title] = []
    private(set) var isLoadingFirst = false
    private(set) var isLoadingMore = false
    private(set) var hasMore = true
    private(set) var didLoad = false
    private(set) var errorMessage: String?

    @ObservationIgnored private let pageLoader: PageLoader
    @ObservationIgnored private var nextPage = 1
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var seenIDs = Set<String>()
    @ObservationIgnored private let maxPages: Int

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        source: MoreListSource,
        maxPages: Int = 20,
        pageLoader: @escaping PageLoader
    ) {
        self.source = source
        self.maxPages = max(1, maxPages)
        self.pageLoader = pageLoader
    }

    func loadFirstIfNeeded() async {
        guard !didLoad, !isLoadingFirst else { return }
        await loadFirst()
    }

    func reload() async {
        generation += 1
        didLoad = false
        items = []
        seenIDs = []
        nextPage = 1
        hasMore = true
        errorMessage = nil
        await loadFirst()
    }

    func loadMoreIfNeeded(after item: Title?) async {
        if let item {
            guard let index = items.firstIndex(where: { $0.id == item.id }),
                  index >= items.count - 3 else { return }
        }
        await loadMore()
    }

    func loadMore() async {
        guard didLoad, hasMore, !isLoadingFirst, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let currentGeneration = generation
        var emptyPages = 0
        while hasMore, !Task.isCancelled {
            guard nextPage <= maxPages else {
                hasMore = false
                return
            }
            let pageNumber = nextPage
            do {
                let page = try await pageLoader(pageNumber)
                guard currentGeneration == generation else { return }
                nextPage += 1
                let before = items.count
                append(page.titles)
                let added = items.count - before
                errorMessage = nil
                if !page.hasMore || page.titles.isEmpty {
                    hasMore = false
                    return
                }
                if added > 0 {
                    return
                }
                emptyPages += 1
                if emptyPages >= 4 {
                    hasMore = false
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                guard currentGeneration == generation else { return }
                errorMessage = error.localizedDescription
                return
            }
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func loadFirst() async {
        guard !isLoadingFirst else { return }
        generation += 1
        let currentGeneration = generation
        isLoadingFirst = true
        errorMessage = nil
        hasMore = true
        nextPage = 1
        seenIDs = []
        items = []
        defer {
            if currentGeneration == generation {
                isLoadingFirst = false
            }
        }
        do {
            let page = try await pageLoader(1)
            guard currentGeneration == generation, !Task.isCancelled else { return }
            append(page.titles)
            nextPage = 2
            hasMore = page.hasMore && !page.titles.isEmpty
            didLoad = true
        } catch is CancellationError {
            return
        } catch {
            guard currentGeneration == generation else { return }
            errorMessage = error.localizedDescription
            hasMore = false
            didLoad = true
        }
    }

    private func append(_ titles: [Title]) {
        for title in titles where seenIDs.insert(title.id).inserted {
            items.append(title)
        }
    }
}
