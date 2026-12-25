import Foundation

public enum LocalStoreError: Error, LocalizedError, Equatable {
    case unsupportedBackupVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedBackupVersion(let version):
            return "Unsupported Vesper backup schema version \(version)."
        }
    }
}

/// Per-Profile Watch Progress, Library, and recommendation state. Stored in
/// its own JSON file so Profiles remain physically isolated on disk.
public struct ProfileState: Codable, Sendable, Equatable {
    public var watchProgress: [WatchProgress]
    public var library: [LibraryItem]
    public var recommendations: ProfileRecommendationState
    /// Names, artwork, and IDs of played Titles. Watch Progress stores only an
    /// ID, and a Title found while TMDB was unreachable has a synthetic one
    /// that cannot be looked up again.
    public var watchedTitles: [Title]
    /// Streams that were watched, oldest first.
    public var rememberedStreams: [RememberedStream]
    /// Recent search queries, newest first. Kept on this iPad only, per Profile.
    public var recentSearches: [String]
    /// Picks from YouTube: today's page, what was watched and the viewer's own
    /// choices.
    public var picks: PicksState
    /// Next Episodes (`NextUpItem.id`) the viewer took off Continue Watching.
    public var hiddenNextEpisodes: [String]

    static let watchedTitleLimit = 300
    static let hiddenNextEpisodeLimit = 100
    static let recentSearchLimit = 8

    mutating func remember(_ stream: RememberedStream) {
        rememberedStreams.removeAll {
            $0.titleID == stream.titleID && $0.episodeID == stream.episodeID
        }
        rememberedStreams.append(stream)
        let sameTitle = rememberedStreams.filter { $0.titleID == stream.titleID }
        if sameTitle.count > RememberedStream.limitPerTitle,
           let oldest = rememberedStreams.firstIndex(where: { $0.titleID == stream.titleID }) {
            rememberedStreams.remove(at: oldest)
        }
        if rememberedStreams.count > RememberedStream.limit {
            rememberedStreams.removeFirst(rememberedStreams.count - RememberedStream.limit)
        }
    }

    /// The Stream this Episode was watched with, or else the last one watched
    /// for any Episode of the same Title.
    func rememberedStream(titleID: String, episodeID: String?) -> RememberedStream? {
        let sameTitle = rememberedStreams.filter { $0.titleID == titleID }
        return sameTitle.last { $0.episodeID == episodeID } ?? sameTitle.last
    }

    /// Remembers a played Title, replacing an entry only with a better one.
    mutating func rememberWatched(_ title: Title) {
        var slim = title
        slim.overview = ""
        let identity = TitleIdentity(title: title)
        if let index = watchedTitles.firstIndex(where: { TitleIdentity(title: $0).key == identity.key }) {
            let known = watchedTitles[index]
            let isBetter = (known.imdbID == nil && slim.imdbID != nil)
                || (known.genres.isEmpty && !slim.genres.isEmpty)
                || (known.posterPath == nil && slim.posterPath != nil)
            if isBetter {
                if slim.imdbID == nil { slim.externalIDs.imdbID = known.imdbID }
                watchedTitles[index] = slim
            }
            return
        }
        watchedTitles.append(slim)
        if watchedTitles.count > Self.watchedTitleLimit {
            watchedTitles.removeFirst(watchedTitles.count - Self.watchedTitleLimit)
        }
    }

    public init(
        watchProgress: [WatchProgress] = [],
        library: [LibraryItem] = [],
        recommendations: ProfileRecommendationState = ProfileRecommendationState(),
        watchedTitles: [Title] = [],
        rememberedStreams: [RememberedStream] = [],
        recentSearches: [String] = [],
        picks: PicksState = PicksState(),
        hiddenNextEpisodes: [String] = []
    ) {
        self.watchProgress = watchProgress
        self.library = library
        self.recommendations = recommendations
        self.watchedTitles = watchedTitles
        self.rememberedStreams = rememberedStreams
        self.recentSearches = recentSearches
        self.picks = picks
        self.hiddenNextEpisodes = hiddenNextEpisodes
    }

    private enum CodingKeys: String, CodingKey {
        case watchProgress
        case library
        case recommendations
        case watchedTitles
        case rememberedStreams
        case recentSearches
        case picks
        case hiddenNextEpisodes
    }

    /// Backward-compatible decoding: `state.json` files and backups written
    /// before recommendations existed only contain `watchProgress` and
    /// `library`, and must keep decoding without losing any data.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.watchProgress = try container.decodeIfPresent([WatchProgress].self, forKey: .watchProgress) ?? []
        self.library = try container.decodeIfPresent([LibraryItem].self, forKey: .library) ?? []
        // Never let unreadable recommendation data cost the viewer their
        // Library or Watch Progress.
        self.recommendations = (try? container.decodeIfPresent(
            ProfileRecommendationState.self,
            forKey: .recommendations
        )) ?? ProfileRecommendationState()
        self.watchedTitles = (try? container.decodeIfPresent([Title].self, forKey: .watchedTitles)) ?? []
        self.rememberedStreams = (try? container.decodeIfPresent(
            [RememberedStream].self,
            forKey: .rememberedStreams
        )) ?? []
        self.recentSearches = (try? container.decodeIfPresent(
            [String].self,
            forKey: .recentSearches
        )) ?? []
        self.picks = (try? container.decodeIfPresent(PicksState.self, forKey: .picks)) ?? PicksState()
        self.hiddenNextEpisodes = (try? container.decodeIfPresent(
            [String].self,
            forKey: .hiddenNextEpisodes
        )) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(watchProgress, forKey: .watchProgress)
        try container.encode(library, forKey: .library)
        try container.encode(recommendations, forKey: .recommendations)
        try container.encode(watchedTitles, forKey: .watchedTitles)
        try container.encode(rememberedStreams, forKey: .rememberedStreams)
        try container.encode(recentSearches, forKey: .recentSearches)
        try container.encode(picks, forKey: .picks)
        try container.encode(hiddenNextEpisodes, forKey: .hiddenNextEpisodes)
    }
}

/// Device-wide state shared across all Profiles: Addons, Plugins, Plugin
/// Repositories, Downloads, Stream Cache, and AppSettings.
public struct SharedState: Codable, Sendable, Equatable {
    public var settings: AppSettings
    public var addons: [Addon]
    public var plugins: [Plugin]
    public var pluginRepositories: [PluginRepository]
    public var downloads: [DownloadItem]
    public var streamCache: [StreamCacheEntry]

    public init(
        settings: AppSettings = AppSettings(),
        addons: [Addon] = [],
        plugins: [Plugin] = [],
        pluginRepositories: [PluginRepository] = [],
        downloads: [DownloadItem] = [],
        streamCache: [StreamCacheEntry] = []
    ) {
        self.settings = settings
        self.addons = addons
        self.plugins = plugins
        self.pluginRepositories = pluginRepositories
        self.downloads = downloads
        self.streamCache = streamCache
    }
}

public struct ProfilesState: Codable, Sendable, Equatable {
    public var profiles: [Profile]
    public var activeProfileID: UUID?

    public init(profiles: [Profile] = [], activeProfileID: UUID? = nil) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
    }
}

/// Portable local settings/state export. Contains everything needed to
/// restore Addons, Plugins, Profiles, Watch Progress, Library, Downloads,
/// Stream Cache metadata, and AppSettings.
public struct VesperBackup: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var exportedAt: Date
    public var profiles: ProfilesState
    public var shared: SharedState
    /// Keyed by lowercased UUID string for clean, human-readable JSON.
    public var profileStates: [String: ProfileState]

    public init(
        schemaVersion: Int = VesperBackup.currentSchemaVersion,
        exportedAt: Date = Date(),
        profiles: ProfilesState,
        shared: SharedState,
        profileStates: [String: ProfileState]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.profiles = profiles
        self.shared = shared
        self.profileStates = profileStates
    }
}

/// Actor-backed, local-first JSON storage under Application Support.
/// No CloudKit or network dependency: disk is the source of truth (ADR-0004).
public actor LocalStore {
    public nonisolated let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        self.baseDirectory = baseDirectory ?? Self.defaultBaseDirectory()
    }

    public static func defaultBaseDirectory() -> URL {
        let fileManager = FileManager.default
        let root = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return root.appendingPathComponent("Vesper", isDirectory: true)
    }

    // MARK: - Paths

    private var profilesURL: URL {
        baseDirectory.appendingPathComponent("profiles.json", isDirectory: false)
    }

    private var sharedURL: URL {
        baseDirectory.appendingPathComponent("shared.json", isDirectory: false)
    }

    private var profilesDirectory: URL {
        baseDirectory.appendingPathComponent("profiles", isDirectory: true)
    }

    private func profileDirectory(for id: UUID) -> URL {
        profilesDirectory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func profileStateURL(for id: UUID) -> URL {
        profileDirectory(for: id).appendingPathComponent("state.json", isDirectory: false)
    }

    /// Derived recommendation caches (extracted taste features, cached Home
    /// shelves, series airing info) live inside the Profile's own directory so
    /// they are isolated between Profiles and removed with the Profile.
    private func recommendationsDirectory(for id: UUID) -> URL {
        profileDirectory(for: id).appendingPathComponent("recommendations", isDirectory: true)
    }

    // MARK: - JSON coding

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Encode Date's native reference-date Double as a decimal string.
        // ISO-8601 formatters truncate to milliseconds, and routing through
        // epoch seconds loses low bits of the reference-date representation
        // on the way back, so either breaks exact save/load equality.
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(String(date.timeIntervalSinceReferenceDate))
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let raw = try? container.decode(String.self) {
                if let seconds = Double(raw) {
                    return Date(timeIntervalSinceReferenceDate: seconds)
                }
                let fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = fractional.date(from: raw) {
                    return date
                }
                let plain = ISO8601DateFormatter()
                plain.formatOptions = [.withInternetDateTime]
                if let date = plain.date(from: raw) {
                    return date
                }
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid date value: \(raw)"
                )
            }
            let seconds = try container.decode(Double.self)
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        return decoder
    }

    private func writeAtomic<T: Encodable>(_ value: T, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(value)
        // `.atomic` writes a sibling temporary file and renames it into place,
        // so a crash mid-write cannot leave a truncated JSON payload.
        try data.write(to: url, options: .atomic)
    }

    private func readOptional<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return nil }
        return try Self.makeDecoder().decode(type, from: data)
    }

    // MARK: - Profiles state

    public func loadProfilesState() throws -> ProfilesState {
        try readOptional(ProfilesState.self, from: profilesURL) ?? ProfilesState()
    }

    public func saveProfilesState(_ state: ProfilesState) throws {
        try writeAtomic(state, to: profilesURL)
    }

    // MARK: - Shared device-wide state

    public func loadSharedState() throws -> SharedState {
        try readOptional(SharedState.self, from: sharedURL) ?? SharedState()
    }

    public func saveSharedState(_ state: SharedState) throws {
        try writeAtomic(state, to: sharedURL)
    }

    // MARK: - Per-Profile isolated state

    public func loadProfileState(id: UUID) throws -> ProfileState {
        try readOptional(ProfileState.self, from: profileStateURL(for: id)) ?? ProfileState()
    }

    public func saveProfileState(_ state: ProfileState, id: UUID) throws {
        try writeAtomic(state, to: profileStateURL(for: id))
    }

    public func deleteProfileState(id: UUID) throws {
        let directory = profileDirectory(for: id)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Per-Profile derived recommendation caches

    /// Loads a derived recommendation cache file (for example
    /// `features.json` or `shelves.json`) for one Profile. Returns nil when
    /// the file is absent or empty; corrupt cache files are treated as absent
    /// so derived data can never block Home.
    public func loadRecommendationCache<T: Decodable>(
        _ type: T.Type,
        name: String,
        profileID: UUID
    ) throws -> T? {
        let url = recommendationsDirectory(for: profileID).appendingPathComponent(name, isDirectory: false)
        do {
            return try readOptional(type, from: url)
        } catch {
            return nil
        }
    }

    public func saveRecommendationCache<T: Encodable>(
        _ value: T,
        name: String,
        profileID: UUID
    ) throws {
        let url = recommendationsDirectory(for: profileID).appendingPathComponent(name, isDirectory: false)
        try writeAtomic(value, to: url)
    }

    /// Removes every derived recommendation cache for a Profile. Called by
    /// "Reset recommendations" and after importing a backup.
    public func deleteRecommendationCache(profileID: UUID) throws {
        let directory = recommendationsDirectory(for: profileID)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Backup export / import

    public func makeBackup() throws -> VesperBackup {
        let profiles = try loadProfilesState()
        let shared = try loadSharedState()
        var states: [String: ProfileState] = [:]
        for profile in profiles.profiles {
            states[profile.id.uuidString.lowercased()] = try loadProfileState(id: profile.id)
        }
        return VesperBackup(
            exportedAt: Date(),
            profiles: profiles,
            shared: shared,
            profileStates: states
        )
    }

    public func exportBackup() throws -> Data {
        let backup = try makeBackup()
        return try Self.makeEncoder().encode(backup)
    }

    public func importBackup(_ data: Data) throws {
        let backup = try Self.makeDecoder().decode(VesperBackup.self, from: data)
        try importBackup(backup)
    }

    public func importBackup(_ backup: VesperBackup) throws {
        guard backup.schemaVersion >= 1,
              backup.schemaVersion <= VesperBackup.currentSchemaVersion else {
            throw LocalStoreError.unsupportedBackupVersion(backup.schemaVersion)
        }

        var profilesState = backup.profiles
        if let active = profilesState.activeProfileID,
           profilesState.profiles.contains(where: { $0.id == active }) {
            // Keep the imported active Profile.
        } else {
            profilesState.activeProfileID = profilesState.profiles.first?.id
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        // Remove on-disk state for Profiles that are not part of the backup.
        let importedIDs = Set(profilesState.profiles.map { $0.id.uuidString.lowercased() })
        if let existingDirectories = try? fileManager.contentsOfDirectory(
            at: profilesDirectory,
            includingPropertiesForKeys: nil
        ) {
            for directory in existingDirectories
            where !importedIDs.contains(directory.lastPathComponent.lowercased()) {
                try fileManager.removeItem(at: directory)
            }
        }

        // Normalize backup keys once for lookup.
        var statesByID: [String: ProfileState] = [:]
        for (key, value) in backup.profileStates {
            statesByID[key.lowercased()] = value
        }

        try saveProfilesState(profilesState)
        try saveSharedState(backup.shared)
        for profile in profilesState.profiles {
            let key = profile.id.uuidString.lowercased()
            let state = statesByID[key] ?? ProfileState()
            // Derived recommendation caches are never part of a backup; drop
            // any existing ones so restored Profiles recompute from their own
            // restored state only.
            try? deleteRecommendationCache(profileID: profile.id)
            try saveProfileState(state, id: profile.id)
        }
    }
}
