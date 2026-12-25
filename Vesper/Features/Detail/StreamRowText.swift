import Foundation

/// Display labels for a Stream row and the top three cards, shared by the
/// Stream page, the film/series hero line, and "Good to know".
enum StreamRowText {
    static let unknownQuality = "SD"

    static func resolutionTier(for stream: Stream) -> Int {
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

    static func qualityLabel(_ stream: Stream) -> String {
        switch resolutionTier(for: stream) {
        case 2160...: return "4K"
        case 1440: return "1440p"
        case 1080: return "1080p"
        case 720: return "720p"
        case 480: return "480p"
        case 360: return "360p"
        default:
            if let raw = stream.quality?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            return unknownQuality
        }
    }

    private static func hdrLabel(for stream: Stream) -> String? {
        let text = [stream.hdrFormat, stream.quality, stream.title]
            .compactMap { $0 }
            .joined(separator: " ")
        let raw = stream.hdrFormat ?? StreamMetadataParser.parseHDRFormat(text)
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lowered = raw.lowercased()
        if lowered == "hdr10" || lowered == "hdr" { return "HDR" }
        if lowered.contains("dolby") || lowered == "dv" || lowered.contains("vision") {
            return "Dolby Vision"
        }
        return raw
    }

    static func topQualityLabel(_ stream: Stream) -> String {
        let quality = qualityLabel(stream)
        guard let hdr = hdrLabel(for: stream) else { return quality }
        if hdr.caseInsensitiveCompare("Dolby Vision") == .orderedSame {
            return "\(quality) DV"
        }
        return "\(quality) HDR"
    }

    static func wayLabel(for ranked: RankedStream) -> String {
        if ranked.isLocalDownload || StreamRanker.isLocalDownload(ranked.stream) {
            return "On this iPad"
        }
        if ranked.stream.isTorrent {
            if let seeders = ranked.stream.seeders {
                return "P2P, \(seeders) seeders"
            }
            return "P2P"
        }
        return "Direct"
    }

    static func wayLabel(for stream: Stream) -> String {
        wayLabel(for: RankedStream(
            stream: stream,
            guardDecision: .allowed,
            isLocalDownload: StreamRanker.isLocalDownload(stream),
            score: 0
        ))
    }

    static func codecAndSoundLabel(for stream: Stream) -> String {
        let text = [stream.title, stream.quality]
            .compactMap { $0 }
            .joined(separator: " ")
        var parts: [String] = []
        if let hdr = hdrLabel(for: stream) {
            parts.append(hdr)
        }
        let codec = stream.codec ?? StreamMetadataParser.parseCodec(text)
        if let codec = codec?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty {
            parts.append(codec)
        }
        if let sound = soundLabel(for: stream, text: text) {
            parts.append(sound)
        }
        if parts.isEmpty {
            let title = stream.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? "Stream" : title
        }
        return parts.joined(separator: ", ")
    }

    private static func soundLabel(for stream: Stream, text: String) -> String? {
        let lowered = text.lowercased()
        if lowered.range(of: #"\b7\.1\b|\b8\s*ch"#, options: .regularExpression) != nil {
            return "7.1 sound"
        }
        if lowered.range(of: #"\b5\.1\b|\b6\s*ch"#, options: .regularExpression) != nil {
            return "5.1 sound"
        }
        if lowered.range(of: #"\bstereo\b|\b2\.0\b|\b2\s*ch"#, options: .regularExpression) != nil {
            return "stereo"
        }
        if let audio = stream.audioFormat?.trimmingCharacters(in: .whitespacesAndNewlines), !audio.isEmpty {
            return audio
        }
        return StreamMetadataParser.parseAudioFormat(text)
    }

    /// Deterministic board-style size ("310 MB", "1.2 GB").
    static func sizeLabel(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let gigabyte = 1_073_741_824.0
        let megabyte = 1_048_576.0
        let kilobyte = 1_024.0
        if Double(bytes) >= gigabyte {
            let value = Double(bytes) / gigabyte
            let text = value >= 10 ? String(format: "%.0f", value) : String(format: "%.1f", value)
            return "\(text.replacingOccurrences(of: ".0", with: "")) GB"
        }
        if Double(bytes) >= megabyte {
            let value = Int((Double(bytes) / megabyte).rounded())
            return "\(max(1, value)) MB"
        }
        if Double(bytes) >= kilobyte {
            let value = Int((Double(bytes) / kilobyte).rounded())
            return "\(max(1, value)) KB"
        }
        return "\(bytes) B"
    }

    static func blockedLabel(_ reason: P2PGuardBlockReason) -> String {
        switch reason {
        case .vpnRequired:
            return "Needs your VPN on"
        case .wifiRequired:
            return "Needs Wi-Fi on"
        }
    }

    static func isLocalDownload(_ ranked: RankedStream) -> Bool {
        ranked.isLocalDownload || StreamRanker.isLocalDownload(ranked.stream)
    }

    /// Best allowed, non-web-page Stream for Play and the Recommended card.
    static func bestPlayable(in ranked: [RankedStream]) -> RankedStream? {
        ranked.first { $0.isAllowed && !$0.opensWebPage }
    }

    static func runtimeLongLabel(_ minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        if minutes >= 60 {
            let hours = minutes / 60
            let rest = minutes % 60
            return rest > 0 ? "\(hours) h \(rest) min" : "\(hours) h"
        }
        return "\(minutes) min"
    }
}
