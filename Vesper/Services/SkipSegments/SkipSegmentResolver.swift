import Foundation

/// Concurrently resolves Skip Segments from IntroDB, AniSkip, and embedded
/// MKV chapters, filtering invalid intervals and merging overlapping
/// same-kind ranges.
public struct SkipSegmentResolver: Sendable {
    public let introDB: IntroDBClient
    public let aniSkip: AniSkipClient

    public init(
        introDB: IntroDBClient = IntroDBClient(),
        aniSkip: AniSkipClient = AniSkipClient()
    ) {
        self.introDB = introDB
        self.aniSkip = aniSkip
    }

    public func resolve(
        imdbID: String?,
        malID: Int?,
        season: Int?,
        episode: Int?,
        isMovie: Bool? = nil,
        episodeLength: TimeInterval? = nil,
        targetID: String? = nil,
        embeddedChapters: [SkipSegment] = []
    ) async -> [SkipSegment] {
        let tvSeason = season
        let tvEpisode = episode
        let treatsAsMovie: Bool = {
            if let isMovie { return isMovie }
            return tvSeason == nil && tvEpisode == nil
        }()

        let collected = await withTaskGroup(of: [SkipSegment].self) { group in
            if let imdbID, !imdbID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if treatsAsMovie {
                    group.addTask {
                        (try? await self.introDB.fetchSegments(
                            imdbID: imdbID,
                            season: nil,
                            episode: nil,
                            targetID: targetID
                        )) ?? []
                    }
                } else if let season = tvSeason, let episode = tvEpisode {
                    group.addTask {
                        (try? await self.introDB.fetchSegments(
                            imdbID: imdbID,
                            season: season,
                            episode: episode,
                            targetID: targetID
                        )) ?? []
                    }
                }
            }

            if let malID, let episode = tvEpisode, episode > 0 {
                group.addTask {
                    (try? await self.aniSkip.fetchSkipTimes(
                        malID: malID,
                        episodeNumber: episode,
                        episodeLength: episodeLength,
                        targetID: targetID
                    )) ?? []
                }
            }

            var results: [SkipSegment] = embeddedChapters.map { chapter in
                var copy = chapter
                if copy.targetID == nil {
                    copy.targetID = targetID
                }
                return copy
            }
            for await part in group {
                results.append(contentsOf: part)
            }
            return results
        }

        return Self.normalize(collected)
    }

    public func resolve(
        for title: Title,
        episode: Episode? = nil,
        episodeLength: TimeInterval? = nil,
        embeddedChapters: [SkipSegment] = []
    ) async -> [SkipSegment] {
        switch title.kind {
        case .movie:
            return await resolve(
                imdbID: title.imdbID,
                malID: title.malID,
                season: nil,
                episode: nil,
                isMovie: true,
                episodeLength: episodeLength,
                targetID: title.id,
                embeddedChapters: embeddedChapters
            )
        case .series:
            guard let episode else {
                return Self.normalize(embeddedChapters)
            }
            let length = episodeLength
                ?? episode.runtimeMinutes.map { Double($0) * 60 }
            return await resolve(
                imdbID: title.imdbID,
                malID: title.malID,
                season: episode.seasonNumber,
                episode: episode.episodeNumber,
                isMovie: false,
                episodeLength: length,
                targetID: episode.id,
                embeddedChapters: embeddedChapters
            )
        }
    }

    // MARK: - Normalization

    private static func normalize(_ segments: [SkipSegment]) -> [SkipSegment] {
        let valid = segments.filter(\.isValid)
        guard !valid.isEmpty else { return [] }

        let grouped = Dictionary(grouping: valid) { segment in
            "\(segment.kind.rawValue)|\(segment.targetID ?? "")"
        }

        var mergedAll: [SkipSegment] = []
        for group in grouped.values {
            let sorted = group.sorted { lhs, rhs in
                if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
                return lhs.endTime < rhs.endTime
            }
            var merged: [SkipSegment] = []
            for segment in sorted {
                if var last = merged.last, segment.startTime < last.endTime {
                    last.startTime = min(last.startTime, segment.startTime)
                    last.endTime = max(last.endTime, segment.endTime)
                    last.source = combineSources(last.source, segment.source)
                    if let confidence = segment.confidence {
                        last.confidence = max(last.confidence ?? confidence, confidence)
                    }
                    merged[merged.count - 1] = last
                } else {
                    merged.append(segment)
                }
            }
            mergedAll.append(contentsOf: merged)
        }

        return mergedAll.sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
            if lhs.kind != rhs.kind { return kindOrder(lhs.kind) < kindOrder(rhs.kind) }
            return (lhs.targetID ?? "") < (rhs.targetID ?? "")
        }
    }

    private static func kindOrder(_ kind: SkipSegmentKind) -> Int {
        switch kind {
        case .recap: return 0
        case .intro: return 1
        case .outro: return 2
        }
    }

    private static func combineSources(_ lhs: String?, _ rhs: String?) -> String? {
        var sources: [String] = []
        for source in [lhs, rhs] {
            guard let source, !source.isEmpty else { continue }
            for piece in source.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if !piece.isEmpty, !sources.contains(piece) {
                    sources.append(piece)
                }
            }
        }
        return sources.isEmpty ? nil : sources.joined(separator: ", ")
    }
}
