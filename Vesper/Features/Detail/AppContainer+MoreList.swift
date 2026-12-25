import Foundation

extension AppContainer {
    /// Builds the full-list loader for a shelf arrow, backed by the app's
    /// TMDB, Cinemeta and recommendation services.
    func makeMoreListLoader(for source: MoreListSource) -> MoreListLoader {
        MoreListLoader(source: source) { [weak self] page in
            guard let self else { throw CancellationError() }
            return try await self.moreListPage(for: source, page: page)
        }
    }

    private var hasTMDBKey: Bool {
        !profileManager.settings.tmdbAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private func moreListPage(for source: MoreListSource, page: Int) async throws -> MoreListPage {
        switch source {
        case .moreLike(let title):
            return try await moreLikePage(title: title, page: page)
        case .collection(let id, _):
            guard page == 1 else { return MoreListPage(titles: [], hasMore: false) }
            let entries = try await tmdbClient.collectionTitles(collectionID: id)
            return MoreListPage(titles: entries.map(\.title), hasMore: false)
        case .company(let kind, let id, _):
            let entries = try await tmdbClient.discover(
                kind: kind,
                companyIDs: [id],
                sortBy: "popularity.desc",
                voteCountMinimum: 0,
                page: page
            )
            return MoreListPage(titles: entries.map(\.title), hasMore: !entries.isEmpty)
        case .person(let kind, let id, _):
            let entries = try await tmdbClient.discover(
                kind: kind,
                personIDs: [id],
                sortBy: "popularity.desc",
                voteCountMinimum: 0,
                page: page
            )
            return MoreListPage(titles: entries.map(\.title), hasMore: !entries.isEmpty)
        case .personName(let kind, let name):
            return try await cinemetaPersonPage(kind: kind, name: name, page: page)
        case .homeShelf(let id, _):
            return try await homeShelfPage(id: id, page: page)
        }
    }

    // MARK: - More like this

    private func moreLikePage(title: Title, page: Int) async throws -> MoreListPage {
        if page == 1 {
            let profileID = profileManager.activeProfileID ?? UUID()
            let ranked = await recommendationService.moreLikeThis(
                for: title,
                profileID: profileID,
                profileState: profileManager.activeProfileState,
                now: Date()
            )
            var titles = ranked.map(\.title).filter { $0.id != title.id }
            if titles.isEmpty {
                titles = try await moreLikeEndpointTitles(title: title, endpointPage: 1)
            }
            let canContinue = !titles.isEmpty && (hasTMDBKey ? title.tmdbID > 0 : true)
            return MoreListPage(titles: titles, hasMore: canContinue)
        }
        if hasTMDBKey, title.tmdbID > 0 {
            let endpointPage = page - 1
            let titles = try await moreLikeTMDBTitles(title: title, endpointPage: endpointPage)
            return MoreListPage(titles: titles, hasMore: !titles.isEmpty)
        }
        let titles = try await moreLikeCinemetaTitles(title: title, page: page)
        return MoreListPage(titles: titles, hasMore: !titles.isEmpty)
    }

    private func moreLikeEndpointTitles(title: Title, endpointPage: Int) async throws -> [Title] {
        if hasTMDBKey, title.tmdbID > 0 {
            return try await moreLikeTMDBTitles(title: title, endpointPage: endpointPage)
        }
        return try await moreLikeCinemetaTitles(title: title, page: endpointPage + 1)
    }

    private func moreLikeTMDBTitles(title: Title, endpointPage: Int) async throws -> [Title] {
        let client = tmdbClient
        let tmdbID = title.tmdbID
        let kind = title.kind
        async let recommendations = try? client.recommendations(tmdbID: tmdbID, kind: kind, page: endpointPage)
        async let similar = try? client.similar(tmdbID: tmdbID, kind: kind, page: endpointPage)
        let combined = (await recommendations ?? []) + (await similar ?? [])
        return deduplicated(combined.map(\.title)).filter { $0.id != title.id }
    }

    private func moreLikeCinemetaTitles(title: Title, page: Int) async throws -> [Title] {
        let client = cinemetaClient
        let genres = GenreVocabulary.canonicalGenres(title.genres)
            .prefix(2)
            .map { GenreVocabulary.cinemetaCatalogGenre(for: $0) }
        let kind = title.kind
        let skip = max(0, (page - 1) * 20)
        let catalogGenres: [String?] = genres.isEmpty ? [nil] : genres.map { Optional($0) }
        let entries = await withTaskGroup(of: [Title].self) { group in
            for genre in catalogGenres {
                for catalogID in ["top", "imdbRating"] {
                    group.addTask {
                        let found = (try? await client.catalogEntries(
                            kind: kind,
                            catalogID: catalogID,
                            genre: genre,
                            limit: 20,
                            skip: skip
                        )) ?? []
                        return found.map(\.title)
                    }
                }
            }
            var collected: [Title] = []
            for await part in group {
                collected.append(contentsOf: part)
            }
            return collected
        }
        return deduplicated(entries).filter { $0.id != title.id }
    }

    // MARK: - More from a director (Cinemeta fallback)

    private func cinemetaPersonPage(kind: TitleKind, name: String, page: Int) async throws -> MoreListPage {
        let client = cinemetaClient
        let skip = max(0, (page - 1) * 20)
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var rawCount = 0
        var titles: [Title] = []
        for catalogID in ["top", "imdbRating"] {
            let entries = (try? await client.catalogEntries(
                kind: kind,
                catalogID: catalogID,
                limit: 20,
                skip: skip
            )) ?? []
            rawCount += entries.count
            for entry in entries where entry.people.contains(where: {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
            }) {
                titles.append(entry.title)
            }
        }
        return MoreListPage(
            titles: deduplicated(titles),
            hasMore: rawCount > 0
        )
    }

    // MARK: - Home shelves

    private func homeShelfPage(id: String, page: Int) async throws -> MoreListPage {
        guard let definition = HomeFeedLoader.definition(id: id) else {
            return MoreListPage(titles: [], hasMore: false)
        }
        if hasTMDBKey {
            do {
                let items = definition.tmdbQueryItems.filter { $0.name != "page" }
                    + [URLQueryItem(name: "page", value: String(page))]
                let json = try await tmdbClient.request(
                    path: definition.tmdbPath,
                    queryItems: items
                )
                let titles = TMDBClient.titles(from: json, defaultKind: definition.kind)
                let totalPages = (json["total_pages"] as? NSNumber)?.intValue
                let hasMore: Bool
                if let totalPages {
                    hasMore = page < totalPages && !titles.isEmpty
                } else {
                    hasMore = !titles.isEmpty
                }
                return MoreListPage(titles: titles, hasMore: hasMore)
            } catch {
                guard definition.cinemetaCatalogID != nil, !Task.isCancelled else { throw error }
            }
        }
        guard let catalogID = definition.cinemetaCatalogID else {
            return MoreListPage(titles: [], hasMore: false)
        }
        let titles = try await cinemetaClient.catalogTitles(
            kind: definition.kind,
            catalogID: catalogID,
            genre: definition.cinemetaGenre,
            limit: 20,
            skip: max(0, (page - 1) * 20)
        )
        return MoreListPage(titles: titles, hasMore: titles.count >= 20)
    }

    private func deduplicated(_ titles: [Title]) -> [Title] {
        var seen = Set<String>()
        return titles.filter { seen.insert($0.id).inserted }
    }
}
