import XCTest
@testable import Vesper

@MainActor
final class MoreListTests: XCTestCase {
    private func title(
        id: Int,
        name: String,
        kind: TitleKind = .movie,
        year: String? = nil,
        runtime: Int? = nil,
        rating: Double? = nil,
        seasons: Int? = nil
    ) -> Title {
        Title(
            tmdbID: id,
            name: name,
            kind: kind,
            releaseDate: year.map { "\($0)-01-01" },
            runtimeMinutes: runtime,
            rating: rating,
            numberOfSeasons: seasons
        )
    }

    func testAvailableFiltersHideEmptyOnes() {
        let movies = [
            title(id: 1, name: "Short", year: "2015", runtime: 12),
            title(id: 2, name: "Long", year: "1927", runtime: 153)
        ]
        XCTAssertEqual(MoreListQuery.availableFilters(for: movies), [.all, .films, .under20])

        let seriesOnly = [
            title(id: 3, name: "Show", kind: .series, year: "2013", runtime: 30, seasons: 2)
        ]
        XCTAssertEqual(MoreListQuery.availableFilters(for: seriesOnly), [.all, .series])
        XCTAssertEqual(MoreListQuery.availableFilters(for: []), [.all])
    }

    func testFiltersAndSorting() {
        let a = title(id: 1, name: "Alpha", year: "2015", runtime: 12, rating: 7.0)
        let b = title(id: 2, name: "Beta", kind: .series, year: "2020", runtime: 30, rating: 9.0, seasons: 2)
        let c = title(id: 3, name: "Gamma", year: "2001", runtime: 4, rating: 8.0)
        let items = [a, b, c]

        XCTAssertEqual(
            MoreListQuery.apply(filter: .films, sort: .closest, to: items).map(\.name),
            ["Alpha", "Gamma"]
        )
        XCTAssertEqual(
            MoreListQuery.apply(filter: .series, sort: .closest, to: items).map(\.name),
            ["Beta"]
        )
        XCTAssertEqual(
            MoreListQuery.apply(filter: .under20, sort: .closest, to: items).map(\.name),
            ["Alpha", "Gamma"]
        )
        XCTAssertEqual(
            MoreListQuery.apply(filter: .all, sort: .newest, to: items).map(\.name),
            ["Beta", "Alpha", "Gamma"]
        )
        XCTAssertEqual(
            MoreListQuery.apply(filter: .all, sort: .bestRated, to: items).map(\.name),
            ["Beta", "Gamma", "Alpha"]
        )
        // Ties keep the source order.
        let tied = [title(id: 4, name: "First", year: "2020", rating: 7), title(id: 5, name: "Second", year: "2020", rating: 7)]
        XCTAssertEqual(
            MoreListQuery.apply(filter: .all, sort: .bestRated, to: tied).map(\.name),
            ["First", "Second"]
        )
        XCTAssertEqual(
            MoreListQuery.apply(filter: .all, sort: .newest, to: tied).map(\.name),
            ["First", "Second"]
        )
    }

    func testSubtitleAndHeadings() {
        let movie = title(id: 1, name: "Elephants Dream", year: "2006", runtime: 11)
        XCTAssertEqual(MoreListFormatting.subtitle(for: movie), "2006 · 11 min")
        let series = title(id: 2, name: "Caminandes", kind: .series, year: "2013", seasons: 1)
        XCTAssertEqual(MoreListFormatting.subtitle(for: series), "2013 · 1 season")

        let seed = Title(tmdbID: 42, name: "Cosmos Laundromat")
        XCTAssertEqual(MoreListSource.moreLike(seed).heading, "More like Cosmos Laundromat")
        XCTAssertEqual(MoreListSource.collection(id: 9, name: "Blender").heading, "More from Blender")
        XCTAssertEqual(
            MoreListSource.company(kind: .movie, id: 7, name: "Blender Studio").heading,
            "More from Blender Studio"
        )
        XCTAssertEqual(
            MoreListSource.person(kind: .movie, id: 8, name: "Mathieu Auvray").heading,
            "More from Mathieu Auvray"
        )
        XCTAssertEqual(
            MoreListSource.personName(kind: .movie, name: "Mathieu Auvray").heading,
            "More from Mathieu Auvray"
        )
        XCTAssertEqual(
            MoreListSource.homeShelf(id: "trending-movies", title: "Trending Movies").heading,
            "Trending Movies"
        )
    }

    func testLoaderPagesInOrderDeduplicatesAndEnds() async {
        let page1 = [
            title(id: 1, name: "One"),
            title(id: 2, name: "Two"),
            title(id: 3, name: "Three")
        ]
        let page2 = [
            title(id: 3, name: "Three again"),
            title(id: 4, name: "Four"),
            title(id: 5, name: "Five")
        ]
        let page3 = [title(id: 6, name: "Six")]
        var calls: [Int] = []
        let loader = MoreListLoader(
            source: .moreLike(title(id: 99, name: "Seed"))
        ) { page in
            calls.append(page)
            switch page {
            case 1: return MoreListPage(titles: page1, hasMore: true)
            case 2: return MoreListPage(titles: page2, hasMore: true)
            case 3: return MoreListPage(titles: page3, hasMore: false)
            default: return MoreListPage(titles: [], hasMore: false)
            }
        }

        await loader.loadFirstIfNeeded()
        XCTAssertEqual(loader.items.map(\.id), ["tmdb:1", "tmdb:2", "tmdb:3"])
        XCTAssertTrue(loader.hasMore)
        XCTAssertEqual(calls, [1])

        await loader.loadMore()
        XCTAssertEqual(loader.items.map(\.id), ["tmdb:1", "tmdb:2", "tmdb:3", "tmdb:4", "tmdb:5"])
        XCTAssertTrue(loader.hasMore)
        XCTAssertEqual(calls, [1, 2])

        await loader.loadMore()
        XCTAssertEqual(loader.items.map(\.id), ["tmdb:1", "tmdb:2", "tmdb:3", "tmdb:4", "tmdb:5", "tmdb:6"])
        XCTAssertFalse(loader.hasMore)
        XCTAssertEqual(calls, [1, 2, 3])

        // Once ended, more scrolling asks for nothing more.
        await loader.loadMore()
        XCTAssertEqual(calls, [1, 2, 3])
    }

    func testRouterOpensMoreListAndGoesBack() {
        let router = AppRouter()
        let source = MoreListSource.homeShelf(id: "popular-movies", title: "Popular Movies")
        router.openMore(source)
        XCTAssertEqual(router.path, [.more(source)])
        XCTAssertFalse(router.showsTopBar)
        router.goBack()
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertTrue(router.showsTopBar)
    }

    func testLoaderErrorKeepsMessageAndReloadRetries() async {
        var shouldFail = true
        let loader = MoreListLoader(source: .homeShelf(id: "shelf", title: "Shelf")) { _ in
            if shouldFail { throw URLError(.notConnectedToInternet) }
            return MoreListPage(titles: [self.title(id: 1, name: "One")], hasMore: false)
        }
        await loader.loadFirstIfNeeded()
        XCTAssertTrue(loader.items.isEmpty)
        XCTAssertNotNil(loader.errorMessage)
        XCTAssertFalse(loader.hasMore)

        shouldFail = false
        await loader.reload()
        XCTAssertEqual(loader.items.map(\.name), ["One"])
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.hasMore)
    }
}
