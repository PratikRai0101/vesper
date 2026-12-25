import Foundation
import Observation

/// One source's answer for a Stream search, used for the live "Still checking"
/// line and the empty-state sentence.
struct StreamSourceStatus: Identifiable, Equatable {
    enum Outcome: Equatable {
        case loaded(Int)
        case timedOut
        case failed(String)
    }

    let id: String
    let name: String
    let outcome: Outcome

    var hadNothing: Bool {
        if case .loaded(0) = outcome { return true }
        return false
    }

    var didNotAnswer: Bool {
        switch outcome {
        case .timedOut, .failed: return true
        case .loaded: return false
        }
    }
}

/// Live Stream search for one Title or Episode. It is owned by the film/series
/// page so the hero line, "Smallest version", the Stream page, and its empty
/// states all read the same search and watch late sources arrive.
@MainActor
@Observable
final class TitleStreamsLoader {
    let title: Title
    let episode: Episode?

    private(set) var candidates: [Stream] = []
    private(set) var ranked: [RankedStream] = []
    private(set) var statuses: [StreamSourceStatus] = []
    private(set) var expectedSourceIDs: Set<String> = []
    private(set) var isFinished = false
    private(set) var hasStarted = false

    @ObservationIgnored private let container: AppContainer
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var hasLocalDownloads = false

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(container: AppContainer, title: Title, episode: Episode?) {
        self.container = container
        self.title = title
        self.episode = episode
    }

    var hasSources: Bool {
        !expectedSourceIDs.isEmpty || hasLocalDownloads
    }

    var pendingSourceCount: Int {
        guard !isFinished else { return 0 }
        let answered = Set(statuses.map(\.id))
        return expectedSourceIDs.subtracting(answered).count
    }

    /// Streams that can actually start right now.
    var bestPlayable: RankedStream? {
        StreamRowText.bestPlayable(in: ranked)
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true
        start()
    }

    func restart() {
        task?.cancel()
        task = nil
        generation += 1
        candidates = []
        ranked = []
        statuses = []
        isFinished = false
        hasLocalDownloads = false
        hasStarted = true
        start()
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    func rerank() {
        guard !candidates.isEmpty else { return }
        ranked = container.rankStreams(candidates)
    }

    /// Waits until a playable Stream arrives or every source has answered, so
    /// Play does not start while a better answer is still on its way unless
    /// there is nothing yet to wait for.
    func waitUntilPlayableOrFinished() async {
        while !isFinished && bestPlayable == nil && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 25_000_000)
            rerank()
        }
    }

    /// Waits for the last source to answer.
    func waitUntilFinished() async {
        while !isFinished && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    // MARK: - Search lifecycle

    private func start() {
        generation += 1
        let currentGeneration = generation
        expectedSourceIDs = Self.expectedSources(
            in: container.profileManager,
            title: title,
            episode: episode
        )
        let aggregator = container.streamAggregator
        let title = title
        let episode = episode
        task = Task { @MainActor [weak self] in
            for await batch in aggregator.streams(for: title, episode: episode) {
                guard let self, !Task.isCancelled, currentGeneration == self.generation else {
                    return
                }
                self.apply(batch)
            }
            guard let self, currentGeneration == self.generation else { return }
            self.isFinished = true
        }
    }

    private func apply(_ batch: StreamBatch) {
        switch batch.source {
        case .localDownload:
            hasLocalDownloads = true
        case .completion:
            isFinished = true
            return
        case .addon, .plugin, .studio:
            let chipID: String
            let name: String
            switch batch.source {
            case .addon(let sourceID):
                chipID = "addon:\(sourceID)"
                name = batch.sourceName ?? sourceID
            case .plugin(let sourceID):
                chipID = "plugin:\(sourceID)"
                name = batch.sourceName ?? sourceID
            case .studio:
                chipID = "studio:\(BlenderStudioSource.providerID)"
                name = batch.sourceName ?? "Blender Studio"
            default:
                chipID = ""
                name = ""
            }
            if let outcome = batch.outcome {
                let mapped: StreamSourceStatus.Outcome
                switch outcome {
                case .loaded(let count): mapped = .loaded(count)
                case .timedOut: mapped = .timedOut
                case .failed(let message): mapped = .failed(message)
                }
                let status = StreamSourceStatus(id: chipID, name: name, outcome: mapped)
                if let index = statuses.firstIndex(where: { $0.id == chipID }) {
                    statuses[index] = status
                } else {
                    statuses.append(status)
                }
            }
        }
        if !batch.streams.isEmpty {
            candidates.append(contentsOf: batch.streams)
            ranked = container.rankStreams(candidates)
        }
        if batch.isFinal {
            isFinished = true
        }
    }

    private static func expectedSources(
        in manager: ProfileManager,
        title: Title,
        episode: Episode?
    ) -> Set<String> {
        var ids = Set<String>()
        for addon in manager.addons where addon.isEnabled {
            let supportsStream = addon.resources.isEmpty
                || addon.resources.contains { $0.lowercased() == "stream" }
            if supportsStream {
                ids.insert("addon:\(addon.id)")
            }
        }
        for plugin in manager.plugins where plugin.isEnabled {
            ids.insert("plugin:\(plugin.id)")
        }
        if manager.settings.blenderStudioEnabled,
           episode == nil,
           BlenderStudioCatalog.film(matching: title) != nil {
            ids.insert("studio:\(BlenderStudioSource.providerID)")
        }
        return ids
    }
}
