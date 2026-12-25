import Foundation

extension AppContainer {
    /// Rebuilds the Title and Episode a Download belongs to from the IDs and
    /// cached metadata, so a Download can be played or found again offline.
    func resolveTitleAndEpisode(for item: DownloadItem) async -> (title: Title, episode: Episode?) {
        let parsedEpisode = item.episodeID.flatMap(Self.parseEpisodeID)
        let libraryTitle = profileManager.library.first(where: { $0.title.id == item.titleID })?.title
        let watchedTitle = profileManager.profileStates.values
            .flatMap(\.watchedTitles)
            .first(where: { $0.id == item.titleID })

        let resolvedTitle: Title
        if let libraryTitle {
            resolvedTitle = libraryTitle
        } else if let watchedTitle {
            resolvedTitle = watchedTitle
        } else if parsedEpisode == nil,
                  let film = BlenderStudioCatalog.film(matching: Title(
                      tmdbID: Self.tmdbID(from: item.titleID) ?? 0,
                      name: item.displayName,
                      kind: .movie
                  )) {
            resolvedTitle = BlenderStudioCatalog.title(for: film)
        } else if let tmdbID = Self.tmdbID(from: item.titleID),
                  !profileManager.settings.tmdbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let details = try? await tmdbClient.titleDetails(
                      tmdbID: tmdbID,
                      kind: parsedEpisode == nil ? .movie : .series
                  ) {
            resolvedTitle = details.title
        } else {
            let kind: TitleKind = parsedEpisode == nil ? .movie : .series
            resolvedTitle = Title(
                tmdbID: Self.tmdbID(from: item.titleID) ?? 0,
                name: Self.baseTitleName(from: item.displayName),
                kind: kind
            )
        }

        var resolvedEpisode: Episode?
        if let parsedEpisode {
            if !profileManager.settings.tmdbAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               resolvedTitle.tmdbID > 0,
               let seasonEpisodes = try? await tmdbClient.seasonEpisodes(
                   tmdbID: resolvedTitle.tmdbID,
                   seasonNumber: parsedEpisode.season
               ) {
                resolvedEpisode = seasonEpisodes.first(where: {
                    $0.seasonNumber == parsedEpisode.season
                        && $0.episodeNumber == parsedEpisode.episode
                })
            }
            if resolvedEpisode == nil {
                resolvedEpisode = Episode(
                    titleID: item.titleID,
                    seasonNumber: parsedEpisode.season,
                    episodeNumber: parsedEpisode.episode,
                    name: Self.episodeName(
                        from: item.displayName,
                        fallback: "Episode \(parsedEpisode.episode)"
                    )
                )
            }
        }
        return (resolvedTitle, resolvedEpisode)
    }

    /// Looks for the same Stream again with the existing Stream search and
    /// remembered-Stream matching. Runs at most once per Download attempt.
    func resolveDirectDownloadSource(
        for item: DownloadItem,
        previous: DirectDownloadSource?
    ) async -> DirectDownloadSource? {
        let resolved = await resolveTitleAndEpisode(for: item)
        let title = resolved.title
        let episode = resolved.episode
        let remembered = previous?.remembered
            ?? profileManager.rememberedStreamAnyProfile(for: title, episode: episode)
        var fallback: Stream?
        for await batch in streamAggregator.streams(for: title, episode: episode) {
            guard !Task.isCancelled else { return nil }
            let ranked = rankStreams(batch.streams)
            if let remembered {
                if let match = remembered.bestMatch(in: ranked, episodeID: episode?.id),
                   let source = makeDirectSource(from: match.stream, item: item, previous: previous) {
                    return source
                }
            } else if fallback == nil,
                      let direct = ranked.first(where: {
                          $0.isAllowed && !$0.isLocalDownload && !$0.opensWebPage
                              && directURL(of: $0.stream) != nil
                      }) {
                fallback = direct.stream
            }
        }
        if let fallback {
            return makeDirectSource(from: fallback, item: item, previous: previous)
        }
        return nil
    }

    private func directURL(of stream: Stream) -> URL? {
        guard case .direct(let url) = stream.source, !url.isFileURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private func makeDirectSource(
        from stream: Stream,
        item: DownloadItem,
        previous: DirectDownloadSource?
    ) -> DirectDownloadSource? {
        guard let url = directURL(of: stream) else { return nil }
        let remembered = RememberedStream(
            stream: stream,
            titleID: item.titleID,
            episodeID: item.episodeID
        ) ?? previous?.remembered
        return DirectDownloadSource(
            itemID: item.id,
            url: url,
            headers: stream.headers,
            displayName: item.displayName,
            streamTitle: stream.title,
            providerID: stream.providerID,
            quality: stream.quality,
            expectedSizeBytes: stream.sizeBytes ?? previous?.expectedSizeBytes,
            remembered: remembered
        )
    }
}
