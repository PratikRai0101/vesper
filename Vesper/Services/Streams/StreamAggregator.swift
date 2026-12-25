import Foundation

public enum StreamBatchSource: Sendable, Equatable, Hashable {
    case localDownload
    case addon(id: String)
    case plugin(id: String)
    case studio
    case completion
}

public enum StreamSourceOutcome: Sendable, Equatable, Hashable {
    case loaded(count: Int)
    case timedOut
    case failed(String)
}

/// Incremental batch of Stream candidates emitted as each source responds.
public struct StreamBatch: Sendable, Equatable {
    public var source: StreamBatchSource
    public var sourceName: String?
    public var streams: [Stream]
    public var outcome: StreamSourceOutcome?
    public var isFinal: Bool

    public init(
        source: StreamBatchSource,
        sourceName: String? = nil,
        streams: [Stream],
        outcome: StreamSourceOutcome? = nil,
        isFinal: Bool = false
    ) {
        self.source = source
        self.sourceName = sourceName
        self.streams = streams
        self.outcome = outcome
        self.isFinal = isFinal
    }
}

/// Queries local Downloads, enabled Stremio Addons, and enabled Nuvio Plugins
/// concurrently and emits incremental `StreamBatch` updates over an
/// `AsyncStream` so the Stream Picker populates live.
public struct StreamAggregator: Sendable {
    private let profileManager: ProfileManager
    private let stremioClient: StremioAddonClient
    private let pluginRuntime: JSPluginRuntime
    private let pluginRepositoryManager: PluginRepositoryManager
    private let downloadManager: DownloadManager?
    private let perSourceTimeout: TimeInterval
    private let tmdbClient: TMDBClient?
    private let blenderStudio: BlenderStudioSource?
    private let blenderEnabled: @Sendable () -> Bool

    init(
        profileManager: ProfileManager,
        stremioClient: StremioAddonClient = StremioAddonClient(),
        pluginRuntime: JSPluginRuntime = JSPluginRuntime(),
        pluginRepositoryManager: PluginRepositoryManager = PluginRepositoryManager(),
        downloadManager: DownloadManager? = nil,
        perSourceTimeout: TimeInterval = 22,
        tmdbClient: TMDBClient? = nil,
        blenderStudio: BlenderStudioSource? = nil,
        blenderEnabled: @escaping @Sendable () -> Bool = { true }
    ) {
        self.profileManager = profileManager
        self.stremioClient = stremioClient
        self.pluginRuntime = pluginRuntime
        self.pluginRepositoryManager = pluginRepositoryManager
        self.downloadManager = downloadManager
        self.perSourceTimeout = max(0.05, perSourceTimeout)
        self.tmdbClient = tmdbClient
        self.blenderStudio = blenderStudio
        self.blenderEnabled = blenderEnabled
    }

    public func streams(for title: Title, episode: Episode? = nil) -> AsyncStream<StreamBatch> {
        AsyncStream { continuation in
            let task = Task<Void, Never> {
                let snapshot = await MainActor.run { () -> SourceSnapshot in
                    let addons = profileManager.addons.filter { addon in
                        guard addon.isEnabled else { return false }
                        return addon.resources.isEmpty
                            || addon.resources.contains { $0.lowercased() == "stream" }
                    }
                    let plugins = profileManager.plugins.filter(\.isEnabled)
                    let local = downloadManager?.localStreams(
                        for: title.id,
                        episodeID: episode?.id
                    ) ?? []
                    let studioFilm: BlenderStudioFilm? = episode == nil && blenderEnabled()
                        ? BlenderStudioCatalog.film(matching: title)
                        : nil
                    return SourceSnapshot(
                        addons: addons,
                        plugins: plugins,
                        localStreams: local,
                        studioFilm: studioFilm
                    )
                }

                if !snapshot.localStreams.isEmpty {
                    continuation.yield(
                        StreamBatch(
                            source: .localDownload,
                            streams: snapshot.localStreams,
                            isFinal: false
                        )
                    )
                }

                let type = title.kind == .movie ? "movie" : "series"
                var resolvedIMDbID = title.externalIDs.imdbID?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if resolvedIMDbID?.isEmpty == true {
                    resolvedIMDbID = nil
                }

                if resolvedIMDbID == nil,
                   let tmdbClient,
                   title.tmdbID > 0 {
                    resolvedIMDbID = await Self.resolveIMDbID(
                        tmdbClient: tmdbClient,
                        tmdbID: title.tmdbID,
                        kind: title.kind,
                        timeout: 4
                    )
                }

                var resolvedTitle = title
                if let resolvedIMDbID, !resolvedIMDbID.isEmpty {
                    resolvedTitle.externalIDs.imdbID = resolvedIMDbID
                }

                let baseID: String
                if let imdbID = resolvedIMDbID, !imdbID.isEmpty {
                    baseID = imdbID
                } else {
                    baseID = "tmdb:\(title.tmdbID)"
                }
                let requestID: String
                if title.kind == .series, let episode {
                    requestID = "\(baseID):\(episode.seasonNumber):\(episode.episodeNumber)"
                } else {
                    requestID = baseID
                }

                await withTaskGroup(of: StreamBatch.self) { group in
                    for addon in snapshot.addons {
                        group.addTask {
                            let (streams, outcome) = await self.fetchAddonStreams(
                                addon: addon,
                                type: type,
                                id: requestID
                            )
                            return StreamBatch(
                                source: .addon(id: addon.id),
                                sourceName: addon.name,
                                streams: streams,
                                outcome: outcome,
                                isFinal: false
                            )
                        }
                    }

                    for plugin in snapshot.plugins {
                        group.addTask {
                            let (streams, outcome) = await self.fetchPluginStreams(
                                plugin: plugin,
                                title: resolvedTitle,
                                episode: episode
                            )
                            return StreamBatch(
                                source: .plugin(id: plugin.id),
                                sourceName: plugin.name,
                                streams: streams,
                                outcome: outcome,
                                isFinal: false
                            )
                        }
                    }

                    if let film = snapshot.studioFilm, let source = self.blenderStudio {
                        group.addTask {
                            let streams = await source.streams(for: film)
                            return StreamBatch(
                                source: .studio,
                                sourceName: "Blender Studio",
                                streams: streams,
                                outcome: streams.isEmpty
                                    ? .failed("Blender Studio didn’t answer")
                                    : .loaded(count: streams.count),
                                isFinal: false
                            )
                        }
                    }

                    for await batch in group {
                        if Task.isCancelled { break }
                        continuation.yield(batch)
                    }
                }

                if !Task.isCancelled {
                    continuation.yield(
                        StreamBatch(source: .completion, streams: [], isFinal: true)
                    )
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private struct SourceSnapshot: Sendable {
        var addons: [Addon]
        var plugins: [Plugin]
        var localStreams: [Stream]
        var studioFilm: BlenderStudioFilm?
    }

    private func fetchAddonStreams(
        addon: Addon,
        type: String,
        id: String
    ) async -> ([Stream], StreamSourceOutcome) {
        let client = stremioClient
        let result: ([Stream], StreamSourceOutcome)? = await Self.runWithTimeout(perSourceTimeout) {
            var lastError: Error?
            for attempt in 0..<2 {
                do {
                    let streams = try await client.fetchStreams(addon: addon, type: type, id: id)
                    return (streams, .loaded(count: streams.count))
                } catch {
                    lastError = error
                    if attempt == 0 && Self.isTransientAddonError(error) && !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        continue
                    }
                    break
                }
            }
            return ([], .failed(lastError?.localizedDescription ?? "Request failed"))
        }
        return result ?? ([], .timedOut)
    }

    private func fetchPluginStreams(
        plugin: Plugin,
        title: Title,
        episode: Episode?
    ) async -> ([Stream], StreamSourceOutcome) {
        let runtime = pluginRuntime
        let repository = pluginRepositoryManager
        let result: ([Stream], StreamSourceOutcome)? = await Self.runWithTimeout(perSourceTimeout) {
            do {
                let script = try repository.loadCachedScript(for: plugin.id)
                let streams = try await runtime.getStreams(
                    plugin: plugin,
                    script: script,
                    title: title,
                    episode: episode
                )
                return (streams, .loaded(count: streams.count))
            } catch let error as JSPluginError {
                if case .timeout = error {
                    return ([], .timedOut)
                }
                return ([], .failed(error.localizedDescription))
            } catch {
                return ([], .failed(error.localizedDescription))
            }
        }
        return result ?? ([], .timedOut)
    }

    private static func isTransientAddonError(_ error: Error) -> Bool {
        if let stremioError = error as? StremioError,
           case .httpStatus(let code) = stremioError {
            return code == 429 || (500...599).contains(code)
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func resolveIMDbID(
        tmdbClient: TMDBClient,
        tmdbID: Int,
        kind: TitleKind,
        timeout: TimeInterval
    ) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                do {
                    let details = try await tmdbClient.titleDetails(tmdbID: tmdbID, kind: kind)
                    let imdbID = details.title.externalIDs.imdbID?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let imdbID, !imdbID.isEmpty else { return nil }
                    return imdbID
                } catch {
                    return nil
                }
            }
            group.addTask {
                let nanoseconds = UInt64(max(0.001, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                return nil
            }
            guard let first = await group.next() else {
                group.cancelAll()
                return nil
            }
            group.cancelAll()
            return first
        }
    }

    private static func runWithTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        operation: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask {
                Optional(await operation())
            }
            group.addTask {
                let nanoseconds = UInt64(max(0.001, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                return nil
            }
            guard let first = await group.next() else {
                group.cancelAll()
                return nil
            }
            group.cancelAll()
            return first
        }
    }
}
