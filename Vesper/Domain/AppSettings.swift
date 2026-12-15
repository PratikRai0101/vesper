import Foundation

/// Device-wide settings shared by every Profile.
public struct AppSettings: Codable, Sendable, Hashable {
    public var tmdbAPIKey: String
    public var streamCacheLimitGB: Int
    public var vpnOnlyP2P: Bool
    public var wifiOnlyP2P: Bool
    public var backgroundDownloadKeepAlive: Bool

    public var streamCacheLimitBytes: Int64 {
        Int64(max(0, streamCacheLimitGB)) * 1_073_741_824
    }

    public init(
        tmdbAPIKey: String = "",
        streamCacheLimitGB: Int = 30,
        vpnOnlyP2P: Bool = false,
        wifiOnlyP2P: Bool = false,
        backgroundDownloadKeepAlive: Bool = true
    ) {
        self.tmdbAPIKey = tmdbAPIKey
        self.streamCacheLimitGB = streamCacheLimitGB
        self.vpnOnlyP2P = vpnOnlyP2P
        self.wifiOnlyP2P = wifiOnlyP2P
        self.backgroundDownloadKeepAlive = backgroundDownloadKeepAlive
    }
}
