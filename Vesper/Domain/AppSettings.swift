import Foundation

/// Device-wide settings shared by every Profile.
public struct AppSettings: Codable, Sendable, Hashable {
    public static let defaultTMDBBaseURL = "https://api.themoviedb.org/3"

    public var tmdbAPIKey: String
    public var tmdbBaseURL: String
    public var streamCacheLimitGB: Int
    public var vpnOnlyP2P: Bool
    public var wifiOnlyP2P: Bool
    public var backgroundDownloadKeepAlive: Bool
    /// Blender Studio's free films come with Vesper unless turned off in Sources.
    public var blenderStudioEnabled: Bool

    public var streamCacheLimitBytes: Int64 {
        Int64(max(0, streamCacheLimitGB)) * 1_073_741_824
    }

    public init(
        tmdbAPIKey: String = "",
        tmdbBaseURL: String = AppSettings.defaultTMDBBaseURL,
        streamCacheLimitGB: Int = 30,
        vpnOnlyP2P: Bool = false,
        wifiOnlyP2P: Bool = false,
        backgroundDownloadKeepAlive: Bool = true,
        blenderStudioEnabled: Bool = true
    ) {
        self.tmdbAPIKey = tmdbAPIKey
        self.tmdbBaseURL = tmdbBaseURL
        self.streamCacheLimitGB = streamCacheLimitGB
        self.vpnOnlyP2P = vpnOnlyP2P
        self.wifiOnlyP2P = wifiOnlyP2P
        self.backgroundDownloadKeepAlive = backgroundDownloadKeepAlive
        self.blenderStudioEnabled = blenderStudioEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case tmdbAPIKey
        case tmdbBaseURL
        case streamCacheLimitGB
        case vpnOnlyP2P
        case wifiOnlyP2P
        case backgroundDownloadKeepAlive
        case blenderStudioEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tmdbAPIKey = try container.decodeIfPresent(String.self, forKey: .tmdbAPIKey) ?? ""
        self.tmdbBaseURL = try container.decodeIfPresent(String.self, forKey: .tmdbBaseURL)
            ?? AppSettings.defaultTMDBBaseURL
        self.streamCacheLimitGB = try container.decodeIfPresent(Int.self, forKey: .streamCacheLimitGB) ?? 30
        self.vpnOnlyP2P = try container.decodeIfPresent(Bool.self, forKey: .vpnOnlyP2P) ?? false
        self.wifiOnlyP2P = try container.decodeIfPresent(Bool.self, forKey: .wifiOnlyP2P) ?? false
        self.backgroundDownloadKeepAlive = try container.decodeIfPresent(
            Bool.self,
            forKey: .backgroundDownloadKeepAlive
        ) ?? true
        self.blenderStudioEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .blenderStudioEnabled
        ) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tmdbAPIKey, forKey: .tmdbAPIKey)
        try container.encode(tmdbBaseURL, forKey: .tmdbBaseURL)
        try container.encode(streamCacheLimitGB, forKey: .streamCacheLimitGB)
        try container.encode(vpnOnlyP2P, forKey: .vpnOnlyP2P)
        try container.encode(wifiOnlyP2P, forKey: .wifiOnlyP2P)
        try container.encode(backgroundDownloadKeepAlive, forKey: .backgroundDownloadKeepAlive)
        try container.encode(blenderStudioEnabled, forKey: .blenderStudioEnabled)
    }
}
