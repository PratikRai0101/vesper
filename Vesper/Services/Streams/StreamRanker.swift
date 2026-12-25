import Foundation
import VideoToolbox

/// A Stream candidate annotated with its P2P safety decision local-Download
/// status, and ranking score.
public struct RankedStream: Sendable, Equatable {
    public var stream: Stream
    public var guardDecision: P2PGuardDecision
    public var isLocalDownload: Bool
    public var score: Int
    /// Links like this one opened a web page instead of a video.
    public var opensWebPage: Bool

    public var isAllowed: Bool { guardDecision.isAllowed }

    public init(
        stream: Stream,
        guardDecision: P2PGuardDecision,
        isLocalDownload: Bool,
        score: Int,
        opensWebPage: Bool = false
    ) {
        self.opensWebPage = opensWebPage
        self.stream = stream
        self.guardDecision = guardDecision
        self.isLocalDownload = isLocalDownload
        self.score = score
    }
}

extension Stream {
    /// The address of a direct link on the internet; nil for torrents and
    /// local files.
    var webURL: URL? {
        guard case .direct(let url) = source,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}

/// Deduplicates and ranks Stream candidates and powers Instant Auto-Play.
public struct StreamRanker: Sendable {
    public let networkGuard: P2PNetworkGuard

    public init(networkGuard: P2PNetworkGuard = P2PNetworkGuard()) {
        self.networkGuard = networkGuard
    }

    public func rank(
        candidates: [Stream],
        settings: AppSettings,
        opensWebPage: (URL) -> Bool = { _ in false }
    ) -> [RankedStream] {
        let deduplicated = deduplicate(candidates)
        let ranked = deduplicated.map { stream -> RankedStream in
            let isLocal = Self.isLocalDownload(stream)
            let decision = networkGuard.evaluate(stream: stream, settings: settings)
            let score = Self.score(stream: stream, isLocalDownload: isLocal)
            return RankedStream(
                stream: stream,
                guardDecision: decision,
                isLocalDownload: isLocal,
                score: score,
                opensWebPage: stream.webURL.map(opensWebPage) ?? false
            )
        }
        return ranked.sorted { lhs, rhs in
            if lhs.opensWebPage != rhs.opensWebPage { return rhs.opensWebPage }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.isLocalDownload != rhs.isLocalDownload { return lhs.isLocalDownload }
            let lhsSeeders = lhs.stream.seeders ?? -1
            let rhsSeeders = rhs.stream.seeders ?? -1
            if lhsSeeders != rhsSeeders { return lhsSeeders > rhsSeeders }
            return lhs.stream.id < rhs.stream.id
        }
    }

    /// Instant Auto-Play picks the highest-ranked stream that the network
    /// guard allows, automatically skipping VPN/Wi-Fi-blocked torrents and
    /// links known to open a web page.
    public func pickAutoPlayStream(from ranked: [RankedStream]) -> RankedStream? {
        let allowed = ranked.filter { $0.guardDecision.isAllowed && !$0.opensWebPage }
        guard !allowed.isEmpty else { return nil }
        return allowed.enumerated().max { lhs, rhs in
            if lhs.element.score != rhs.element.score {
                return lhs.element.score < rhs.element.score
            }
            // Preserve the earlier (already higher-ranked) entry on ties.
            return lhs.offset > rhs.offset
        }?.element
    }

    // MARK: - Deduplication

    public static func deduplicationKey(for stream: Stream) -> String {
        switch stream.source {
        case .direct(let url):
            return "direct:\(url.absoluteString)"
        case .torrent(let magnetURI, let infoHash, let fileIndex, _):
            let hash = StreamCacheManager.normalizedInfoHash(infoHash)
                ?? StreamCacheManager.infoHash(fromMagnet: magnetURI)
                ?? magnetURI.lowercased()
            return "torrent:\(hash):\(fileIndex.map(String.init) ?? "-")"
        }
    }

    private func deduplicate(_ candidates: [Stream]) -> [Stream] {
        var order: [String] = []
        var byKey: [String: Stream] = [:]
        for stream in candidates {
            let key = Self.deduplicationKey(for: stream)
            if let existing = byKey[key] {
                byKey[key] = Self.preferredCopy(existing, stream)
            } else {
                order.append(key)
                byKey[key] = stream
            }
        }
        return order.compactMap { byKey[$0] }
    }

    private static func metadataFieldCount(_ stream: Stream) -> Int {
        var count = 0
        if let title = stream.title, !title.isEmpty { count += 1 }
        if let quality = stream.quality, !quality.isEmpty { count += 1 }
        if stream.seeders != nil { count += 1 }
        if let size = stream.sizeBytes, size > 0 { count += 1 }
        if let hdr = stream.hdrFormat, !hdr.isEmpty { count += 1 }
        if let codec = stream.codec, !codec.isEmpty { count += 1 }
        if let audio = stream.audioFormat, !audio.isEmpty { count += 1 }
        if !stream.subtitles.isEmpty { count += 1 }
        if !stream.headers.isEmpty { count += 1 }
        if stream.providerKind != nil { count += 1 }
        if stream.providerID != nil { count += 1 }
        return count
    }

    private static func preferredCopy(_ lhs: Stream, _ rhs: Stream) -> Stream {
        let lhsMetadata = metadataFieldCount(lhs)
        let rhsMetadata = metadataFieldCount(rhs)
        let lhsSeeders = lhs.seeders ?? -1
        let rhsSeeders = rhs.seeders ?? -1
        let lhsWins = lhsMetadata > rhsMetadata
            || (lhsMetadata == rhsMetadata && lhsSeeders >= rhsSeeders)
        var primary = lhsWins ? lhs : rhs
        let secondary = lhsWins ? rhs : lhs

        if primary.title?.isEmpty ?? true { primary.title = secondary.title }
        if primary.quality?.isEmpty ?? true { primary.quality = secondary.quality }
        if primary.hdrFormat?.isEmpty ?? true { primary.hdrFormat = secondary.hdrFormat }
        if primary.codec?.isEmpty ?? true { primary.codec = secondary.codec }
        if primary.audioFormat?.isEmpty ?? true { primary.audioFormat = secondary.audioFormat }
        if let otherSeeders = secondary.seeders {
            primary.seeders = max(primary.seeders ?? 0, otherSeeders)
        }
        if primary.sizeBytes == nil || (primary.sizeBytes ?? 0) == 0 {
            primary.sizeBytes = secondary.sizeBytes
        }
        if primary.subtitles.isEmpty {
            primary.subtitles = secondary.subtitles
        }
        for (key, value) in secondary.headers where primary.headers[key] == nil {
            primary.headers[key] = value
        }
        return primary
    }

    // MARK: - Ranking score

    public static func isLocalDownload(_ stream: Stream) -> Bool {
        if stream.id.hasPrefix("download:") || stream.providerID?.hasPrefix("download:") == true {
            return true
        }
        if case .direct(let url) = stream.source, url.isFileURL {
            return true
        }
        return false
    }

    private static func resolutionTier(for stream: Stream) -> Int {
        let text = [stream.quality, stream.title]
            .compactMap { $0 }
            .joined(separator: " ")
        if let parsed = StreamMetadataParser.parseQuality(text)?.lowercased() {
            switch parsed {
            case "2160p": return 2160
            case "1440p": return 1440
            case "1080p": return 1080
            case "720p": return 720
            case "480p": return 480
            case "360p": return 360
            default: break
            }
        }
        let lowered = text.lowercased()
        if lowered.contains("sd") || lowered.contains("dvd") { return 480 }
        return 0
    }

    private static func resolutionScore(_ tier: Int) -> Int {
        switch tier {
        case 2160: return 600_000
        case 1440: return 480_000
        case 1080: return 360_000
        case 720: return 240_000
        case 480: return 120_000
        case 360: return 60_000
        default: return 30_000
        }
    }

    private static func hdrTier(for stream: Stream) -> Int {
        let text = [stream.hdrFormat, stream.title]
            .compactMap { $0 }
            .joined(separator: " ")
        let format = (stream.hdrFormat ?? StreamMetadataParser.parseHDRFormat(text))?.lowercased()
        guard let format, !format.isEmpty else { return 0 }
        if format.contains("dolby") || format.contains("vision")
            || format.contains("dovi") || format == "dv" {
            return 5
        }
        if format.contains("hdr10+") || format.contains("hdr10plus") {
            return 4
        }
        if format.contains("hdr10") {
            return 3
        }
        if format.contains("hdr") {
            return 2
        }
        if format.contains("hlg") {
            return 1
        }
        return 0
    }

    /// Older iPads decode AV1 on the processor, which is hot and drains the
    /// battery.
    public static let decodesAV1InHardware = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    public static func score(
        stream: Stream,
        isLocalDownload: Bool,
        decodesAV1InHardware: Bool = decodesAV1InHardware
    ) -> Int {
        var score = 0
        if isLocalDownload {
            score += 10_000_000
        }
        score += resolutionScore(resolutionTier(for: stream))
        score += hdrTier(for: stream) * 3_000

        if stream.isTorrent {
            if let seeders = stream.seeders {
                switch seeders {
                case 50...: score += 3_000
                case 10..<50: score += 2_400
                case 3..<10: score += 1_800
                case 1..<3: score += 1_200
                default: break
                }
            } else {
                score += 600
            }
        } else {
            score += 2_000
        }

        if let size = stream.sizeBytes, size > 0 {
            score += 50
            let gigabytes = Double(size) / 1_073_741_824.0
            if gigabytes < 0.075 {
                score -= 400
            } else if gigabytes > 80 {
                score -= 800
            } else {
                score += Int(min(400, gigabytes * 40))
            }
        } else {
            score -= 50
        }

        if let codec = stream.codec?.lowercased() {
            if codec.contains("av1") {
                // Below every other Stream of the same resolution.
                score += decodesAV1InHardware ? 100 : -30_000
            } else if codec.contains("hevc") || codec.contains("265") {
                score += 100
            }
        }
        if let audio = stream.audioFormat?.lowercased() {
            if audio.contains("atmos") || audio.contains("truehd") {
                score += 100
            } else if audio.contains("dts") || audio.contains("eac3") {
                score += 50
            }
        }
        return score
    }
}
