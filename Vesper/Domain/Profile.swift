import Foundation

public enum StreamStartMode: String, Codable, Sendable, CaseIterable, Hashable {
    case picker
    case autoPlay
}

/// OAuth tokens for an optional per-Profile Trakt or Simkl connection.
public struct TrackerCredentials: Codable, Sendable, Hashable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var username: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        username: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.username = username
    }
}

public struct PlaybackPreferences: Codable, Sendable, Hashable {
    public var streamStartMode: StreamStartMode
    public var autoPlayNextEpisode: Bool
    public var autoSkipIntro: Bool
    public var autoSkipRecap: Bool
    public var autoSkipOutro: Bool
    public var subtitleLanguage: String?
    public var audioLanguage: String?
    public var playbackSpeed: Double

    public init(
        streamStartMode: StreamStartMode = .picker,
        autoPlayNextEpisode: Bool = true,
        autoSkipIntro: Bool = true,
        autoSkipRecap: Bool = true,
        autoSkipOutro: Bool = false,
        subtitleLanguage: String? = nil,
        audioLanguage: String? = nil,
        playbackSpeed: Double = 1.0
    ) {
        self.streamStartMode = streamStartMode
        self.autoPlayNextEpisode = autoPlayNextEpisode
        self.autoSkipIntro = autoSkipIntro
        self.autoSkipRecap = autoSkipRecap
        self.autoSkipOutro = autoSkipOutro
        self.subtitleLanguage = subtitleLanguage
        self.audioLanguage = audioLanguage
        self.playbackSpeed = playbackSpeed
    }
}

/// An isolated viewer space owning its own Watch Progress, Library, tracker
/// sync, and playback preferences, while sharing device-wide Addons, Plugins,
/// and Downloads.
public struct Profile: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var avatarSymbol: String
    /// The face the viewer chose. `nil` means Vesper picks one.
    public var picture: ProfilePicture?
    public var createdAt: Date
    public var updatedAt: Date
    public var playbackPreferences: PlaybackPreferences
    public var traktCredentials: TrackerCredentials?
    public var simklCredentials: TrackerCredentials?
    public var lastSyncedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        avatarSymbol: String = "person.crop.circle",
        picture: ProfilePicture? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        playbackPreferences: PlaybackPreferences = PlaybackPreferences(),
        traktCredentials: TrackerCredentials? = nil,
        simklCredentials: TrackerCredentials? = nil,
        lastSyncedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.avatarSymbol = avatarSymbol
        self.picture = picture
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.playbackPreferences = playbackPreferences
        self.traktCredentials = traktCredentials
        self.simklCredentials = simklCredentials
        self.lastSyncedAt = lastSyncedAt
    }
}
