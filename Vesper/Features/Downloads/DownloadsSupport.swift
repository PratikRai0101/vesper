import Foundation

// MARK: - Resolved download metadata

/// The Title and Episode a Download belongs to, plus the artwork and copy
/// derived from them.
@MainActor
struct DownloadMetadata: Equatable, Sendable {
    let title: Title
    let episode: Episode?

    init(title: Title, episode: Episode?) {
        self.title = title
        self.episode = episode
    }

    static func fallback(for item: DownloadItem) -> DownloadMetadata {
        let parsed = item.episodeID.flatMap { AppContainer.parseEpisodeID($0) }
        let kind: TitleKind = parsed == nil ? .movie : .series
        let title = Title(
            tmdbID: AppContainer.tmdbID(from: item.titleID) ?? 0,
            name: AppContainer.baseTitleName(from: item.displayName),
            kind: kind
        )
        let episode = parsed.map {
            Episode(
                titleID: item.titleID,
                seasonNumber: $0.season,
                episodeNumber: $0.episode,
                name: AppContainer.episodeName(
                    from: item.displayName,
                    fallback: "Episode \($0.episode)"
                )
            )
        }
        return DownloadMetadata(title: title, episode: episode)
    }

    var isSeries: Bool {
        episode != nil || title.kind == .series
    }

    var imageURL: URL? {
        if let episode,
           let still = episode.stillPath,
           let url = TMDBImageURL.still(still, size: "w500") {
            return url
        }
        return TMDBImageURL.backdrop(title.backdropPath, size: "w780")
            ?? TMDBImageURL.poster(title.posterPath, size: "w500")
    }

    var episodeTag: String? {
        episode.map { "S\($0.seasonNumber) · E\($0.episodeNumber)" }
    }

    /// Episode name when it has a real one, else the series name.
    var displayName: String {
        if let episode {
            let trimmed = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let generic = trimmed.range(
                of: #"^episode\s+\d+$"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            if !trimmed.isEmpty, !generic {
                return trimmed
            }
            return title.name
        }
        return title.name
    }

    var runtimeLine: String? {
        VesperFormat.minutesText(episode?.runtimeMinutes)
            ?? VesperFormat.minutesText(title.runtimeMinutes)
    }
}

// MARK: - Row text

enum DownloadDetail {
    static func isTorrent(_ item: DownloadItem) -> Bool {
        item.magnetURI != nil || item.infoHash != nil
    }

    /// "412 of 690 MB" when both sides share a unit, else "180 MB of 1.1 GB".
    static func sizeProgress(downloaded: Int64, total: Int64) -> String {
        guard total > 0 else { return VesperFormat.bytes(downloaded) }
        let leading = VesperFormat.bytes(downloaded)
        let trailing = VesperFormat.bytes(total)
        let leadingParts = leading.split(separator: " ")
        let trailingParts = trailing.split(separator: " ")
        if leadingParts.count == 2, trailingParts.count == 2,
           leadingParts[1] == trailingParts[1] {
            return "\(leadingParts[0]) of \(trailing)"
        }
        return "\(leading) of \(trailing)"
    }

    /// Detail line under the title on "On the way" rows and the finished list.
    static func text(
        for item: DownloadItem,
        stats: DownloadLiveStats?,
        activeDownloadName: String?
    ) -> String {
        switch item.state {
        case .completed:
            return item.totalBytes > 0
                ? VesperFormat.bytes(max(item.totalBytes, item.downloadedBytes))
                : "Saved on this iPad"
        case .downloading:
            var parts: [String] = []
            if item.totalBytes > 0 {
                parts.append(
                    sizeProgress(downloaded: item.downloadedBytes, total: item.totalBytes)
                )
            } else {
                parts.append(VesperFormat.bytes(item.downloadedBytes))
            }
            if let stats {
                parts.append(VesperFormat.speed(stats.downloadSpeedBps))
                if isTorrent(item), stats.livePeers > 0 {
                    let peers = stats.livePeers
                    parts.append("\(peers) \(peers == 1 ? "peer" : "peers")")
                }
            }
            return parts.joined(separator: " · ")
        case .paused:
            if item.totalBytes > 0 {
                return "Paused · \(sizeProgress(downloaded: item.downloadedBytes, total: item.totalBytes))"
            }
            return "Paused · \(VesperFormat.bytes(item.downloadedBytes))"
        case .queued:
            if let reason = item.waitingReason?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reason.isEmpty {
                return reason.lowercased().hasPrefix("waiting") ? reason : "Waiting for \(reason)"
            }
            if let activeDownloadName, !activeDownloadName.isEmpty {
                return "Waiting for \(activeDownloadName)"
            }
            return "Waiting"
        case .failed:
            let message = item.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return message.isEmpty ? "Download failed" : message
        }
    }

    static func activeDownloadName(in downloads: [DownloadItem]) -> String? {
        downloads
            .filter { $0.state == .downloading }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id < rhs.id
            }
            .first?
            .displayName
    }
}

// MARK: - Three ready without internet

struct DownloadReadyPick: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case finish
        case nextEpisode
        case notStarted

        var eyebrow: String {
            switch self {
            case .finish: return "Finish it"
            case .nextEpisode: return "Next episode"
            case .notStarted: return "Not started"
            }
        }
    }

    let id: String
    let kind: Kind
    let downloadID: String
    let title: Title
    let displayTitle: String
    let subtitle: String?
    let imageURL: URL?
    let progress: Double?

    var eyebrow: String { kind.eyebrow }

    var accessibilityLabel: String {
        [eyebrow, displayTitle, subtitle ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

/// Chooses up to three finished Downloads: one to finish (in-progress Watch
/// Progress), the next Episode after one finished, then something not started.
/// Never includes an unfinished Download and never repeats a download.
@MainActor
enum DownloadsReadyPlanner {
    static func picks(
        downloads: [DownloadItem],
        progress: [WatchProgress],
        metadata: [String: DownloadMetadata],
        limit: Int = 3
    ) -> [DownloadReadyPick] {
        struct Entry {
            let item: DownloadItem
            let meta: DownloadMetadata
            let completedAt: Date
            let episode: (season: Int, episode: Int)?
        }

        let completed = downloads
            .filter { $0.state == .completed }
            .sorted { lhs, rhs in
                let left = lhs.completedAt ?? lhs.createdAt
                let right = rhs.completedAt ?? rhs.createdAt
                if left != right { return left > right }
                return lhs.id < rhs.id
            }

        var seenKeys = Set<String>()
        var entries: [Entry] = []
        for item in completed {
            let key = "\(item.titleID)|\(item.episodeID ?? "")"
            guard seenKeys.insert(key).inserted else { continue }
            let meta = metadata[item.id] ?? .fallback(for: item)
            let episode = item.episodeID.flatMap { AppContainer.parseEpisodeID($0) }
            entries.append(
                Entry(
                    item: item,
                    meta: meta,
                    completedAt: item.completedAt ?? item.createdAt,
                    episode: episode.map { ($0.season, $0.episode) }
                )
            )
        }
        guard !entries.isEmpty else { return [] }

        func matches(_ record: WatchProgress, _ entry: Entry) -> Bool {
            guard record.target.titleID == entry.item.titleID else { return false }
            switch record.target {
            case .title:
                return entry.episode == nil
            case .episode(_, let season, let number):
                guard let episode = entry.episode else { return false }
                return episode.season == season && episode.episode == number
            }
        }

        let unfinished = progress
            .filter { !$0.isCompleted && ($0.positionSeconds > 0 || $0.durationSeconds > 0) }
            .sorted { $0.updatedAt > $1.updatedAt }

        var picks: [DownloadReadyPick] = []
        var usedDownloadIDs = Set<String>()
        var usedTitleIDs = Set<String>()

        // 1. Finish it.
        if let record = unfinished.first(where: { r in entries.contains { matches(r, $0) } }),
           let entry = entries.first(where: { matches(record, $0) }) {
            var fraction = record.durationSeconds > 0 ? record.progressFraction : nil
            var minutesLeft: Int?
            if record.durationSeconds > 0 {
                minutesLeft = max(
                    1,
                    Int(((record.durationSeconds - record.positionSeconds) / 60).rounded())
                )
            } else if let runtime = entry.meta.episode?.runtimeMinutes ?? entry.meta.title.runtimeMinutes,
                      runtime > 0, let f = fraction {
                minutesLeft = max(1, Int((Double(runtime) * (1 - f)).rounded()))
            }
            if fraction == nil { fraction = nil }
            picks.append(
                DownloadReadyPick(
                    id: "finish:\(entry.item.id)",
                    kind: .finish,
                    downloadID: entry.item.id,
                    title: entry.meta.title,
                    displayTitle: entry.meta.displayName,
                    subtitle: minutesLeft.map { "\($0) min left" },
                    imageURL: entry.meta.imageURL,
                    progress: fraction
                )
            )
            usedDownloadIDs.insert(entry.item.id)
            usedTitleIDs.insert(entry.item.titleID)
        }

        // 2. Next episode after an Episode that was finished.
        if picks.count < limit {
            let seriesIDs = Set(entries.compactMap { entry -> String? in
                guard entry.episode != nil else { return nil }
                return entry.item.titleID
            })
            struct NextCandidate {
                let entry: Entry
                let lastWatchedAt: Date
            }
            var candidates: [NextCandidate] = []
            for titleID in seriesIDs where !usedTitleIDs.contains(titleID) {
                let completedEpisodes: [(season: Int, episode: Int, at: Date)] = progress.compactMap { record in
                    guard record.isCompleted,
                          case .episode(let recordTitleID, let season, let number) = record.target,
                          recordTitleID == titleID, season >= 1 else { return nil }
                    return (season, number, record.updatedAt)
                }
                guard let last = completedEpisodes.max(by: { lhs, rhs in
                    if lhs.season != rhs.season { return lhs.season < rhs.season }
                    if lhs.episode != rhs.episode { return lhs.episode < rhs.episode }
                    return lhs.at < rhs.at
                }) else { continue }
                let watchedKeys = Set(completedEpisodes.map { "\($0.season)-\($0.episode)" })
                let next = entries
                    .filter { entry in
                        guard entry.item.titleID == titleID,
                              !usedDownloadIDs.contains(entry.item.id),
                              let episode = entry.episode,
                              episode.season >= 1 else { return false }
                        let after = episode.season > last.season
                            || (episode.season == last.season && episode.episode > last.episode)
                        return after && !watchedKeys.contains("\(episode.season)-\(episode.episode)")
                    }
                    .sorted { lhs, rhs in
                        let l = lhs.episode!
                        let r = rhs.episode!
                        if l.season != r.season { return l.season < r.season }
                        return l.episode < r.episode
                    }
                    .first
                if let next {
                    candidates.append(NextCandidate(entry: next, lastWatchedAt: last.at))
                }
            }
            if let chosen = candidates.sorted(by: { $0.lastWatchedAt > $1.lastWatchedAt }).first {
                let entry = chosen.entry
                picks.append(
                    DownloadReadyPick(
                        id: "next:\(entry.item.id)",
                        kind: .nextEpisode,
                        downloadID: entry.item.id,
                        title: entry.meta.title,
                        displayTitle: entry.meta.displayName,
                        subtitle: entry.meta.runtimeLine ?? entry.meta.episodeTag,
                        imageURL: entry.meta.imageURL,
                        progress: nil
                    )
                )
                usedDownloadIDs.insert(entry.item.id)
                usedTitleIDs.insert(entry.item.titleID)
            }
        }

        // 3. Something not started, preferring Titles not already shown.
        if picks.count < limit {
            var remaining = entries.filter { !usedDownloadIDs.contains($0.item.id) }
            let uniqueTitles = remaining.filter { !usedTitleIDs.contains($0.item.titleID) }
            remaining = uniqueTitles + remaining.filter { usedTitleIDs.contains($0.item.titleID) }
            for entry in remaining {
                guard picks.count < limit else { break }
                guard usedDownloadIDs.insert(entry.item.id).inserted else { continue }
                usedTitleIDs.insert(entry.item.titleID)
                picks.append(
                    DownloadReadyPick(
                        id: "notStarted:\(entry.item.id)",
                        kind: .notStarted,
                        downloadID: entry.item.id,
                        title: entry.meta.title,
                        displayTitle: entry.meta.displayName,
                        subtitle: entry.meta.runtimeLine ?? entry.meta.episodeTag,
                        imageURL: entry.meta.imageURL,
                        progress: nil
                    )
                )
            }
        }

        return Array(picks.prefix(limit))
    }
}

// MARK: - Finished downloads grouped by series

struct FinishedDownloadRow: Identifiable, Equatable, Sendable {
    let id: String
    let item: DownloadItem
    let displayName: String
    let detail: String
    let imageURL: URL?
    let isSeries: Bool

    var accessibilityLabel: String {
        [displayName, detail].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

struct FinishedDownloadGroup: Identifiable, Equatable, Sendable {
    let id: String
    let titleName: String
    let isSeries: Bool
    let rows: [FinishedDownloadRow]
    let totalBytes: Int64

    var subtitle: String {
        guard isSeries else { return VesperFormat.bytes(totalBytes) }
        let count = rows.count
        let episodes = "\(count) \(count == 1 ? "episode" : "episodes")"
        let size = VesperFormat.bytes(totalBytes)
        return "\(episodes) · \(size)"
    }
}

@MainActor
enum DownloadsGrouping {
    static func finishedGroups(
        downloads: [DownloadItem],
        metadata: [String: DownloadMetadata]
    ) -> [FinishedDownloadGroup] {
        let completed = downloads.filter { $0.state == .completed }
        let grouped = Dictionary(grouping: completed, by: \.titleID)
        var groups: [(group: FinishedDownloadGroup, latestDate: Date)] = []

        for (titleID, items) in grouped {
            var seenEpisodes = Set<String>()
            var resolved: [(item: DownloadItem, meta: DownloadMetadata, episode: (season: Int, episode: Int)?)] = []
            for item in items.sorted(by: { lhs, rhs in
                let left = lhs.completedAt ?? lhs.createdAt
                let right = rhs.completedAt ?? rhs.createdAt
                if left != right { return left < right }
                return lhs.id < rhs.id
            }) {
                let episode = item.episodeID.flatMap { AppContainer.parseEpisodeID($0) }
                let dedupeKey = item.episodeID ?? "movie"
                guard seenEpisodes.insert(dedupeKey).inserted else { continue }
                let meta = metadata[item.id] ?? .fallback(for: item)
                resolved.append((item, meta, episode.map { ($0.season, $0.episode) }))
            }
            guard !resolved.isEmpty else { continue }

            let isSeries = resolved.contains { $0.episode != nil || $0.meta.isSeries }
            resolved.sort { lhs, rhs in
                if let l = lhs.episode, let r = rhs.episode {
                    if l.season != r.season { return l.season < r.season }
                    if l.episode != r.episode { return l.episode < r.episode }
                } else if lhs.episode != nil {
                    return true
                } else if rhs.episode != nil {
                    return false
                }
                let left = lhs.item.completedAt ?? lhs.item.createdAt
                let right = rhs.item.completedAt ?? rhs.item.createdAt
                if left != right { return left < right }
                return lhs.item.id < rhs.item.id
            }

            let rows = resolved.map { entry -> FinishedDownloadRow in
                let size: String = {
                    let bytes = max(entry.item.totalBytes, entry.item.downloadedBytes)
                    return bytes > 0 ? VesperFormat.bytes(bytes) : "Saved on this iPad"
                }()
                let detail: String
                if let episode = entry.episode {
                    detail = "S\(episode.season) · E\(episode.episode) · \(size)"
                } else {
                    detail = size
                }
                return FinishedDownloadRow(
                    id: entry.item.id,
                    item: entry.item,
                    displayName: entry.meta.displayName,
                    detail: detail,
                    imageURL: entry.meta.imageURL,
                    isSeries: isSeries
                )
            }
            let totalBytes = resolved.reduce(Int64(0)) { sum, entry in
                sum + max(entry.item.totalBytes, entry.item.downloadedBytes)
            }
            let latestDate = resolved.map { $0.item.completedAt ?? $0.item.createdAt }.max() ?? .distantPast
            let titleName = resolved.first?.meta.title.name ?? AppContainer.baseTitleName(from: items.first?.displayName ?? titleID)
            groups.append((
                FinishedDownloadGroup(
                    id: titleID,
                    titleName: titleName,
                    isSeries: isSeries,
                    rows: rows,
                    totalBytes: totalBytes
                ),
                latestDate
            ))
        }
        return groups
            .sorted { lhs, rhs in
                if lhs.latestDate != rhs.latestDate { return lhs.latestDate > rhs.latestDate }
                return lhs.group.id < rhs.group.id
            }
            .map(\.group)
    }
}
