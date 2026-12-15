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

/// Per-Profile Watch Progress and Library. Stored in its own JSON file so
/// Profiles remain physically isolated on disk.
public struct ProfileState: Codable, Sendable, Equatable {
    public var watchProgress: [WatchProgress]
    public var library: [LibraryItem]

    public init(watchProgress: [WatchProgress] = [], library: [LibraryItem] = []) {
        self.watchProgress = watchProgress
        self.library = library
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
            try saveProfileState(state, id: profile.id)
        }
    }
}
