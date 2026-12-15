import Foundation

/// Filter chips for the live Stream Picker.
enum StreamPickerFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case fourK
    case hd1080
    case hd720
    case p2p
    case direct
    case downloaded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .fourK: return "4K"
        case .hd1080: return "1080p"
        case .hd720: return "720p"
        case .p2p: return "P2P"
        case .direct: return "Direct"
        case .downloaded: return "Downloaded"
        }
    }

    func matches(_ ranked: RankedStream) -> Bool {
        let stream = ranked.stream
        let isDownloaded = ranked.isLocalDownload
            || StreamRanker.isLocalDownload(stream)
            || stream.id.hasPrefix("download:")
            || stream.providerID?.hasPrefix("download:") == true

        switch self {
        case .all:
            return true
        case .fourK:
            return Self.resolutionTier(for: stream) >= 2160
        case .hd1080:
            return Self.resolutionTier(for: stream) == 1080
        case .hd720:
            return Self.resolutionTier(for: stream) == 720
        case .p2p:
            return stream.isTorrent && !isDownloaded
        case .direct:
            return !stream.isTorrent && !isDownloaded
        case .downloaded:
            return isDownloaded
        }
    }

    func apply(to streams: [RankedStream]) -> [RankedStream] {
        streams.filter(matches)
    }

    func filter(_ streams: [RankedStream]) -> [RankedStream] {
        apply(to: streams)
    }

    private static func resolutionTier(for stream: Stream) -> Int {
        let text = [stream.quality, stream.title]
            .compactMap { $0 }
            .joined(separator: " ")
        let parsed = stream.quality ?? StreamMetadataParser.parseQuality(text)
        if let parsed = parsed?.lowercased() {
            switch parsed {
            case "2160p", "4k", "uhd":
                return 2160
            case "1440p", "2k":
                return 1440
            case "1080p":
                return 1080
            case "720p":
                return 720
            case "480p":
                return 480
            case "360p":
                return 360
            default:
                break
            }
        }
        let lowered = text.lowercased()
        if lowered.range(of: #"\b(4k|2160p|uhd)\b"#, options: .regularExpression) != nil {
            return 2160
        }
        if lowered.contains("1080p") { return 1080 }
        if lowered.contains("720p") { return 720 }
        if lowered.contains("480p") { return 480 }
        if lowered.contains("360p") { return 360 }
        return 0
    }
}
