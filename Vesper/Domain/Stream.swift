import Foundation

/// Where a playable Stream comes from: either a direct network URL or a P2P
/// torrent reference.
public enum StreamSource: Codable, Sendable, Hashable {
    case direct(url: URL)
    case torrent(
        magnetURI: String,
        infoHash: String?,
        fileIndex: Int?,
        fileName: String?
    )

    public var isTorrent: Bool {
        if case .torrent = self { return true }
        return false
    }
}

public enum StreamProviderKind: String, Codable, Sendable, CaseIterable, Hashable {
    case addon
    case plugin
    /// A film that comes with Vesper (Blender Studio).
    case studio
}

public struct StreamSubtitle: Codable, Sendable, Hashable {
    public var url: URL
    public var language: String
    public var label: String?

    public init(url: URL, language: String, label: String? = nil) {
        self.url = url
        self.language = language
        self.label = label
    }
}

/// A single playable candidate returned by an Addon or Plugin.
public struct Stream: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String?
    public var source: StreamSource
    public var providerKind: StreamProviderKind?
    public var providerID: String?
    public var quality: String?
    public var seeders: Int?
    public var sizeBytes: Int64?
    public var headers: [String: String]
    public var subtitles: [StreamSubtitle]
    public var hdrFormat: String?
    public var codec: String?
    public var audioFormat: String?
    /// Frames per second, when the source states it.
    public var fps: Double?
    /// False for a Stream that can play but not be saved (e.g. a film whose
    /// source turns downloads off). Old saved Streams have no value and allow it.
    public var downloadable: Bool?

    public var isTorrent: Bool { source.isTorrent }
    public var allowsDownload: Bool { downloadable ?? true }

    public init(
        id: String,
        title: String? = nil,
        source: StreamSource,
        providerKind: StreamProviderKind? = nil,
        providerID: String? = nil,
        quality: String? = nil,
        seeders: Int? = nil,
        sizeBytes: Int64? = nil,
        headers: [String: String] = [:],
        subtitles: [StreamSubtitle] = [],
        hdrFormat: String? = nil,
        codec: String? = nil,
        audioFormat: String? = nil,
        fps: Double? = nil,
        downloadable: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.providerKind = providerKind
        self.providerID = providerID
        self.quality = quality
        self.seeders = seeders
        self.sizeBytes = sizeBytes
        self.headers = headers
        self.subtitles = subtitles
        self.hdrFormat = hdrFormat
        self.codec = codec
        self.audioFormat = audioFormat
        self.fps = fps
        self.downloadable = downloadable
    }
}
