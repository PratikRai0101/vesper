import Foundation

public enum StreamBatchSource: Sendable, Equatable, Hashable {
    case localDownload
    case addon(id: String)
    case plugin(id: String)
    case completion
}

/// Incremental batch of Stream candidates emitted as each source responds.
public struct StreamBatch: Sendable, Equatable {
    public var source: StreamBatchSource
    public var streams: [Stream]
    public var isFinal: Bool

    public init(source: StreamBatchSource, streams: [Stream], isFinal: Bool = false) {
        self.source = source
        self.streams = streams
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

    public init(
        profileManager: ProfileManager,
        stremioClient: StremioAddonClient = StremioAddonClient(),
        pluginRuntime: JSPluginRuntime = JSPluginRuntime(),
        pluginRepositoryManager: PluginRepositoryManager = PluginRepositoryManager(),
        downloadManager: DownloadManager? = nil,
        perSourceTimeout: TimeInterval = 8,
        tmdbClient: TMDBClient? = nil
    ) {
        self.profileManager = profileManager
        self.stremioClient = stremioClient
        self.pluginRuntime = pluginRuntime
        self.pluginRepositoryManager = pluginRepositoryManager
        self.downloadManager = downloadManager
        self.perSourceTimeout = max(0.05, perSourceTimeout)
        self.tmdbClient = tmdbClient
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
                    return SourceSnapshot(addons: addons, plugins: plugins, localStreams: local)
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

                await withTaskGroup(of: (StreamBatchSource, [Stream])?.self) { group in
                    for addon in snapshot.addons {
                        group.addTask {
                            let streams = await self.fetchAddonStreams(
                                addon: addon,
                                type: type,
                                id: requestID
                            )
                            if streams.isEmpty { return nil }
                            let result: (StreamBatchSource, [Stream]) = (
                                StreamBatchSource.addon(id: addon.id),
                                streams
                            )
                            return result
                        }
                    }

                    for plugin in snapshot.plugins {
                        group.addTask {
                            let streams = await self.fetchPluginStreams(
                                plugin: plugin,
                                title: resolvedTitle,
                                episode: episode
                            )
                            if streams.isEmpty { return nil }
                            let result: (StreamBatchSource, [Stream]) = (
                                StreamBatchSource.plugin(id: plugin.id),
                                streams
                            )
                            return result
                        }
                    }

                    for await result in group {
                        if Task.isCancelled { break }
                        if let result {
                            continuation.yield(
                                StreamBatch(
                                    source: result.0,
                                    streams: result.1,
                                    isFinal: false
                                )
                            )
                        }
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
    }

    private func fetchAddonStreams(
        addon: Addon,
        type: String,
        id: String
    ) async -> [Stream] {
        let client = stremioClient
        let result: [Stream]? = await Self.runWithTimeout(perSourceTimeout) {
            do {
                return try await client.fetchStreams(addon: addon, type: type, id: id)
            } catch {
                return []
            }
        }
        return result ?? []
    }

    private func fetchPluginStreams(
        plugin: Plugin,
        title: Title,
        episode: Episode?
    ) async -> [Stream] {
        let runtime = pluginRuntime
        let repository = pluginRepositoryManager
        let result: [Stream]? = await Self.runWithTimeout(perSourceTimeout) {
            do {
                let script = try repository.loadCachedScript(for: plugin.id)
                return try await runtime.getStreams(
                    plugin: plugin,
                    script: script,
                    title: title,
                    episode: episode
                )
            } catch {
                return []
            }
        }
        return result ?? []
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
