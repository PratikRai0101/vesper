import Foundation

/// A running search of every source. It can be read in two parts: until a
/// Stream can start, and the rest while that Stream already plays.
@MainActor
final class StreamSearch {
    private let batches: AsyncStream<StreamBatch>
    private(set) var candidates: [Stream] = []

    init(batches: AsyncStream<StreamBatch>) {
        self.batches = batches
    }

    func next() async -> StreamBatch? {
        for await batch in batches {
            candidates.append(contentsOf: batch.streams)
            return batch.isFinal ? nil : batch
        }
        return nil
    }
}

struct StreamStart {
    var outcome: StreamStartOutcome
    /// What is left of the search, for the list of other Streams.
    var search: StreamSearch?
}

extension AppContainer {
    private var streamStartMode: StreamStartMode {
        profileManager.activeProfile?.playbackPreferences.streamStartMode ?? .picker
    }

    /// Whether Play can start a Stream without showing the Stream Picker.
    func startsWithoutPicker(title: Title, episode: Episode?) -> Bool {
        streamStartMode == .autoPlay
            || profileManager.rememberedStream(for: title, episode: episode) != nil
    }

    /// Chooses what to play, in this order: a Download, the Stream this was
    /// watched with, the same release for another Episode, and then whatever
    /// the start mode says.
    func prepareStreamStart(
        title: Title,
        episode: Episode?,
        watching: RememberedStream? = nil,
        mode: StreamStartMode? = nil
    ) async -> StreamStart {
        let mode = mode ?? streamStartMode
        let remembered = watching ?? profileManager.rememberedStream(for: title, episode: episode)

        let downloads = rankStreams(downloadManager.localStreams(for: title.id, episodeID: episode?.id))
        if let download = downloads.first {
            return StreamStart(
                outcome: .autoPlay(stream: download, available: downloads),
                search: newSearch(title: title, episode: episode)
            )
        }

        if let remembered, let torrent = remembered.torrent,
           let saved = rankStreams([torrent]).first {
            if saved.isAllowed, remembered.episodeID == episode?.id {
                return StreamStart(
                    outcome: .autoPlay(stream: saved, available: [saved]),
                    search: newSearch(title: title, episode: episode)
                )
            }
            if !saved.isAllowed, mode == .picker {
                return StreamStart(outcome: .openPicker(
                    message: "The Stream you used last time is blocked by your P2P safety settings. Choose another one."
                ))
            }
        }

        let notFound = StreamStart(outcome: .openPicker(
            message: "The Stream you used last time wasn't found here. Choose another one."
        ))
        if mode == .picker {
            guard let remembered else { return StreamStart(outcome: .openPicker(message: nil)) }
            guard isSourceEnabled(remembered.providerID) else { return notFound }
        }

        let search = newSearch(title: title, episode: episode)
        while let batch = await search.next() {
            if remembered?.isTorrent ?? true, batch.streams.contains(where: \.isTorrent) {
                Task { await prewarmTorrentEngineIfAllowed() }
            }
            guard let remembered else { continue }
            // Sources are matched one at a time: merging equal Streams from
            // several sources keeps only one source's name.
            if let match = remembered.bestMatch(
                in: rankStreams(batch.streams),
                episodeID: episode?.id
            ) {
                return StreamStart(
                    outcome: .autoPlay(stream: match, available: rankStreams(search.candidates)),
                    search: search
                )
            }
            let isItsSource = batch.source == remembered.providerID.map { .addon(id: $0) }
                || batch.source == remembered.providerID.map { .plugin(id: $0) }
                || (batch.source == .studio && remembered.providerID == BlenderStudioSource.providerID)
            if isItsSource, mode == .picker { return notFound }
        }
        guard mode == .autoPlay else { return notFound }
        return StreamStart(outcome: StreamStartPolicy.decide(
            rankedStreams: rankStreams(search.candidates),
            streamStartMode: .autoPlay
        ))
    }

    /// Fills the player's list of other Streams while it already plays.
    func finish(_ search: StreamSearch, for controller: PlayerController) {
        Task { [weak self, weak controller] in
            var isRunning = true
            while isRunning {
                isRunning = await search.next() != nil
                guard let self, let controller, !controller.isClosed else { return }
                controller.offerStreams(self.rankStreams(search.candidates))
            }
        }
    }

    private func newSearch(title: Title, episode: Episode?) -> StreamSearch {
        StreamSearch(batches: streamAggregator.streams(for: title, episode: episode))
    }

    private func isSourceEnabled(_ providerID: String?) -> Bool {
        if providerID == BlenderStudioSource.providerID {
            return profileManager.settings.blenderStudioEnabled
        }
        return profileManager.addons.contains { $0.id == providerID && $0.isEnabled }
            || profileManager.plugins.contains { $0.id == providerID && $0.isEnabled }
    }
}
