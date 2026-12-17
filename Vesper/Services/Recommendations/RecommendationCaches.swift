import Foundation

// MARK: - Feature cache

/// One cached feature extraction. Features are derived from ordinary TMDB or
/// Cinemeta metadata and cached per Profile on disk.
public struct CachedTasteFeature: Codable, Sendable, Hashable {
    public var features: TitleTasteFeatures
    /// "tmdb" or "cinemeta".
    public var source: String
    public var fetchedAt: Date

    public init(features: TitleTasteFeatures, source: String, fetchedAt: Date) {
        self.features = features
        self.source = source
        self.fetchedAt = fetchedAt
    }
}

public struct TasteFeatureCacheFile: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var entries: [String: CachedTasteFeature]

    public init(schemaVersion: Int = TasteFeatureCacheFile.currentSchemaVersion, entries: [String: CachedTasteFeature] = [:]) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        self.entries = try container.decodeIfPresent([String: CachedTasteFeature].self, forKey: .entries) ?? [:]
    }
}

// MARK: - Airing / episode cache

/// Cached Episode list and airing summary for one series Title.
public struct CachedSeriesEpisodes: Codable, Sendable, Hashable {
    public var info: SeriesAiringInfo
    public var episodes: [NextUpEpisode]

    public init(info: SeriesAiringInfo, episodes: [NextUpEpisode]) {
        self.info = info
        self.episodes = episodes
    }
}

public struct AiringCacheFile: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var entries: [String: CachedSeriesEpisodes]

    public init(schemaVersion: Int = AiringCacheFile.currentSchemaVersion, entries: [String: CachedSeriesEpisodes] = [:]) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case entries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        self.entries = try container.decodeIfPresent([String: CachedSeriesEpisodes].self, forKey: .entries) ?? [:]
    }
}

// MARK: - Fingerprint

/// A stable hash of everything in a Profile that can change personalized
/// shelves (progress, library, feedback, preference flags). The UI compares
/// the cached shelves' fingerprint with the current one to decide whether a
/// quiet refresh is needed.
public enum RecommendationFingerprint {
    public static func make(profileID: UUID, state: ProfileState) -> String {
        var parts: [String] = ["recs-v1", profileID.uuidString.lowercased()]
        let onboarding = state.recommendations.onboarding
        parts.append("enabled:\(onboarding.isEnabled ? 1 : 0)")
        parts.append("dismissed:\(onboarding.isPickerDismissed ? 1 : 0)")
        for record in state.watchProgress.sorted(by: { $0.id < $1.id }) {
            // Only milestones count. Playback saves its position every few
            // seconds, and refetching shelves each time would compete with
            // the stream for bandwidth.
            let stage: String
            if record.isCompleted {
                stage = "done"
            } else if record.progressFraction >= RecommendationConfiguration.default.abandonedProgressThreshold {
                stage = "partial"
            } else {
                stage = record.positionSeconds > 0 ? "started" : "none"
            }
            let day = Int((record.updatedAt.timeIntervalSinceReferenceDate / 86_400).rounded(.down))
            parts.append("p:\(record.target.id)|\(stage)|\(day)")
        }
        for item in state.library.sorted(by: { lhs, rhs in
            if lhs.title.kind != rhs.title.kind { return lhs.title.kind.rawValue < rhs.title.kind.rawValue }
            if lhs.title.tmdbID != rhs.title.tmdbID { return lhs.title.tmdbID < rhs.title.tmdbID }
            return lhs.title.name < rhs.title.name
        }) {
            let title = item.title
            parts.append(
                "l:\(title.kind.rawValue):\(title.tmdbID)|\(title.imdbID ?? "")|\(title.name)|\(title.genres.joined(separator: "/"))|\(title.rating ?? 0)|\(title.releaseDate ?? "")|\(title.posterPath ?? "")|\(item.addedAt.timeIntervalSinceReferenceDate)"
            )
        }
        for feedback in state.recommendations.feedback.sorted(by: { $0.titleKey < $1.titleKey }) {
            parts.append("f:\(feedback.titleKey)|\(feedback.kind.rawValue)|\(feedback.updatedAt.timeIntervalSinceReferenceDate)")
        }
        return StableRandom.hex(StableRandom.fnv1a64(parts.joined(separator: "\n")))
    }

    /// Hash of upstream configuration that, when changed, forces a refresh
    /// (for example the TMDB key or base URL).
    public static func configurationKey(tmdbKey: String, tmdbBaseURL: String) -> String {
        StableRandom.hex(StableRandom.fnv1a64("cfg|\(tmdbKey.trimmingCharacters(in: .whitespacesAndNewlines))|\(tmdbBaseURL)"))
    }
}

// MARK: - Limited concurrency helper

/// Runs async operations with at most `limit` in flight, preserving input
/// order in the result array.
func withLimitedConcurrency<T: Sendable>(
    limit: Int,
    operations: [@Sendable () async -> T]
) async -> [T] {
    let count = operations.count
    guard count > 0 else { return [] }
    let maxConcurrent = max(1, min(limit, count))
    return await withTaskGroup(of: (Int, T).self) { group in
        var nextIndex = 0
        while nextIndex < maxConcurrent {
            let index = nextIndex
            let operation = operations[index]
            group.addTask {
                (index, await operation())
            }
            nextIndex += 1
        }
        var results = [T?](repeating: nil, count: count)
        while let (index, value) = await group.next() {
            results[index] = value
            if nextIndex < count {
                let index = nextIndex
                let operation = operations[index]
                group.addTask {
                    (index, await operation())
                }
                nextIndex += 1
            }
        }
        return results.compactMap { $0 }
    }
}
