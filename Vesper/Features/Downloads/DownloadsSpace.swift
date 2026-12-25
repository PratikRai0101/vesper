import Foundation

// MARK: - Space on this iPad

struct DownloadSpaceSnapshot: Equatable, Sendable {
    let downloadsBytes: Int64
    let cacheBytes: Int64
    let cacheLimitBytes: Int64
    let freeBytes: Int64?
    let downloadsFraction: Double
    let cacheFraction: Double

    static let zero = DownloadSpaceSnapshot(
        downloadsBytes: 0,
        cacheBytes: 0,
        cacheLimitBytes: 0,
        freeBytes: nil
    )

    init(
        downloadsBytes: Int64,
        cacheBytes: Int64,
        cacheLimitBytes: Int64,
        freeBytes: Int64?
    ) {
        let downloads = max(0, downloadsBytes)
        let cache = max(0, cacheBytes)
        self.downloadsBytes = downloads
        self.cacheBytes = cache
        self.cacheLimitBytes = max(0, cacheLimitBytes)
        self.freeBytes = freeBytes
        if let freeBytes, freeBytes >= 0 {
            let total = Double(downloads + cache + freeBytes)
            if total > 0 {
                self.downloadsFraction = Double(downloads) / total
                self.cacheFraction = Double(cache) / total
            } else {
                self.downloadsFraction = 0
                self.cacheFraction = 0
            }
        } else {
            self.downloadsFraction = 0
            self.cacheFraction = 0
        }
    }

    /// ByteCountFormatter says "Zero KB" for 0; the boards use sizes like
    /// "2.1 GB", so show an explicit zero instead.
    static func formatted(_ bytes: Int64) -> String {
        bytes <= 0 ? "0 MB" : VesperFormat.bytes(bytes)
    }

    var downloadsText: String { Self.formatted(downloadsBytes) }

    var cacheText: String {
        guard cacheLimitBytes > 0 else { return Self.formatted(cacheBytes) }
        // The Settings limit is stored in whole GB (1 GiB units) so show it
        // the way it was chosen ("5 GB"), not as "5.4 GB".
        let gib = Int64(1_073_741_824)
        if cacheLimitBytes % gib == 0 {
            return "\(Self.formatted(cacheBytes)) of \(cacheLimitBytes / gib) GB"
        }
        return "\(Self.formatted(cacheBytes)) of \(Self.formatted(cacheLimitBytes))"
    }

    var freeText: String {
        guard let freeBytes else { return "—" }
        return Self.freeSpaceText(freeBytes)
    }

    /// Free space is shown in whole GB once it is 10 GB or more ("68 GB"),
    /// matching the boards, and with the usual size text below that.
    static func freeSpaceText(_ bytes: Int64) -> String {
        let gigabytes = Double(max(0, bytes)) / 1_000_000_000
        if gigabytes >= 10 {
            return "\(Int(gigabytes.rounded())) GB"
        }
        return VesperFormat.bytes(max(0, bytes))
    }

    var hasFreeSpace: Bool { freeBytes != nil }

    /// Space taken by Downloads: finished ones keep their file, unfinished
    /// ones only count what has been written so far.
    static func downloadsBytes(in downloads: [DownloadItem]) -> Int64 {
        downloads.reduce(Int64(0)) { total, item in
            switch item.state {
            case .completed:
                return total + max(item.totalBytes, item.downloadedBytes)
            default:
                return total + max(0, item.downloadedBytes)
            }
        }
    }

    static func make(
        downloads: [DownloadItem],
        cacheBytes: Int64,
        cacheLimitBytes: Int64,
        freeBytes: Int64?
    ) -> DownloadSpaceSnapshot {
        DownloadSpaceSnapshot(
            downloadsBytes: downloadsBytes(in: downloads),
            cacheBytes: cacheBytes,
            cacheLimitBytes: cacheLimitBytes,
            freeBytes: freeBytes
        )
    }
}

// MARK: - Dialog copy

struct DownloadDialogText: Equatable, Sendable {
    let title: String
    let message: String
    let destructiveTitle: String
    let safeTitle: String
}

enum DownloadsDialogCopy {
    static func stop(_ item: DownloadItem) -> DownloadDialogText {
        let message: String
        if item.downloadedBytes > 0 {
            message = "The \(VesperFormat.bytes(item.downloadedBytes)) you already have goes too."
        } else {
            message = "What you already have goes too."
        }
        return DownloadDialogText(
            title: "Stop downloading \(item.displayName)?",
            message: message,
            destructiveTitle: "Stop and delete",
            safeTitle: "Keep going"
        )
    }

    static func delete(_ item: DownloadItem) -> DownloadDialogText {
        let bytes = max(item.totalBytes, item.downloadedBytes)
        let message: String
        if bytes > 0 {
            message = "The \(VesperFormat.bytes(bytes)) saved on this iPad goes too."
        } else {
            message = "It will no longer be on this iPad."
        }
        return DownloadDialogText(
            title: "Delete \(item.displayName)?",
            message: message,
            destructiveTitle: "Delete",
            safeTitle: "Keep"
        )
    }

    static func clearCache(cacheBytes: Int64) -> DownloadDialogText {
        DownloadDialogText(
            title: "Clear \(VesperFormat.bytes(max(0, cacheBytes)))?",
            message: "Your next few streams may take longer to start. Downloads stay.",
            destructiveTitle: "Clear",
            safeTitle: "Cancel"
        )
    }

    static func emptyMessage(freeBytes: Int64?) -> String {
        if let freeBytes {
            return "Download something before a flight or a weak connection. You have \(DownloadSpaceSnapshot.freeSpaceText(freeBytes).replacingOccurrences(of: " ", with: "\u{00A0}")) free."
        }
        return "Download something before a flight or a weak connection."
    }
}

// MARK: - Three worth taking with you

struct DownloadSuggestion: Identifiable, Equatable, Sendable {
    let id: String
    let title: Title
    let eyebrow: String
    let subtitle: String
    let imageURL: URL?

    var cardItem: VesperWideCardItem {
        VesperWideCardItem(
            id: id,
            imageURL: imageURL,
            eyebrow: eyebrow,
            title: title.name,
            subtitle: subtitle,
            accessibilityLabel: "\(eyebrow), \(title.name), \(subtitle)"
        )
    }
}

enum DownloadSuggestions {
    /// Recommended Titles worth downloading before a trip. A size is shown
    /// only when a remembered Stream for that Title knows it.
    static func worthTaking(
        rankedPool: [RankedTitle],
        pickerSuggestions: [Title] = [],
        state: ProfileState,
        rememberedStreams: [RememberedStream],
        limit: Int = 3
    ) -> [DownloadSuggestion] {
        var picks = SearchThreePlanner.threeYouHaventSeen(
            from: rankedPool,
            state: state,
            limit: limit
        ).map(\.title)
        if picks.isEmpty {
            picks = SearchThreePlanner.threeYouHaventSeen(
                from: pickerSuggestions,
                state: state,
                limit: limit
            )
        }
        return picks.map { title in
            let size = knownSize(for: title, in: rememberedStreams)
            let eyebrow: String
            let subtitle: String
            switch title.kind {
            case .movie:
                eyebrow = size.map { VesperFormat.bytes($0) } ?? "Film"
                subtitle = VesperFormat.minutesText(title.runtimeMinutes)
                    ?? VesperFormat.year(from: title.releaseDate)
                    ?? "Film"
            case .series:
                eyebrow = size.map { "Whole series, \(VesperFormat.bytes($0))" } ?? "Whole series"
                if let seasons = title.numberOfSeasons, seasons > 0 {
                    subtitle = seasons == 1 ? "1 season" : "\(seasons) seasons"
                } else {
                    subtitle = VesperFormat.year(from: title.releaseDate) ?? "Series"
                }
            }
            let imageURL = TMDBImageURL.backdrop(title.backdropPath, size: "w780")
                ?? TMDBImageURL.poster(title.posterPath, size: "w500")
            return DownloadSuggestion(
                id: TitleIdentity(title: title).key,
                title: title,
                eyebrow: eyebrow,
                subtitle: subtitle,
                imageURL: imageURL
            )
        }
    }

    /// A whole-series size counts only when the remembered Stream is for the
    /// whole series (no Episode ID), so an Episode size is never mislabeled.
    static func knownSize(for title: Title, in rememberedStreams: [RememberedStream]) -> Int64? {
        rememberedStreams.last { stream in
            guard stream.titleID == title.id,
                  let size = stream.sizeBytes, size > 0 else { return false }
            if title.kind == .series { return stream.episodeID == nil }
            return true
        }?.sizeBytes
    }
}
