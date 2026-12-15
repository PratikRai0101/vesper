import Foundation

/// Parsed structured stream badges detected in Stremio/Plugin stream labels.
public struct StreamMetadata: Sendable, Equatable {
    public var quality: String?
    public var hdrFormat: String?
    public var codec: String?
    public var audioFormat: String?
    public var seeders: Int?
    public var sizeBytes: Int64?

    public init(
        quality: String? = nil,
        hdrFormat: String? = nil,
        codec: String? = nil,
        audioFormat: String? = nil,
        seeders: Int? = nil,
        sizeBytes: Int64? = nil
    ) {
        self.quality = quality
        self.hdrFormat = hdrFormat
        self.codec = codec
        self.audioFormat = audioFormat
        self.seeders = seeders
        self.sizeBytes = sizeBytes
    }
}

public enum StreamMetadataParser {
    public static func parse(_ text: String) -> StreamMetadata {
        guard !text.isEmpty else { return StreamMetadata() }
        return StreamMetadata(
            quality: parseQuality(text),
            hdrFormat: parseHDRFormat(text),
            codec: parseCodec(text),
            audioFormat: parseAudioFormat(text),
            seeders: parseSeeders(text),
            sizeBytes: parseSize(text)
        )
    }

    public static func parseQuality(_ text: String) -> String? {
        if firstMatch(#"\b(2160p|4k|uhd)\b"#, in: text) != nil {
            return "2160p"
        }
        if firstMatch(#"\b(1440p|2k)\b"#, in: text) != nil {
            return "1440p"
        }
        if firstMatch(#"\b1080p\b"#, in: text) != nil {
            return "1080p"
        }
        if firstMatch(#"\b720p\b"#, in: text) != nil {
            return "720p"
        }
        if firstMatch(#"\b480p\b"#, in: text) != nil {
            return "480p"
        }
        if firstMatch(#"\b360p\b"#, in: text) != nil {
            return "360p"
        }
        return nil
    }

    public static func parseHDRFormat(_ text: String) -> String? {
        if firstMatch(#"dolby\s*vision|dolbyvision|dovi|\bdv\b"#, in: text) != nil {
            return "Dolby Vision"
        }
        if firstMatch(#"hdr10\+|hdr10plus"#, in: text) != nil {
            return "HDR10+"
        }
        if firstMatch(#"hdr10\b"#, in: text) != nil {
            return "HDR10"
        }
        if firstMatch(#"\bhdr\b"#, in: text) != nil {
            return "HDR"
        }
        if firstMatch(#"\bhlg\b"#, in: text) != nil {
            return "HLG"
        }
        return nil
    }

    public static func parseCodec(_ text: String) -> String? {
        if firstMatch(#"x265|h\.?265|hevc"#, in: text) != nil {
            return "HEVC"
        }
        if firstMatch(#"x264|h\.?264|\bavc\b"#, in: text) != nil {
            return "H.264"
        }
        if firstMatch(#"\bav1\b"#, in: text) != nil {
            return "AV1"
        }
        if firstMatch(#"\bvp9\b"#, in: text) != nil {
            return "VP9"
        }
        if firstMatch(#"mpeg-?2"#, in: text) != nil {
            return "MPEG-2"
        }
        if firstMatch(#"\bvc-?1\b"#, in: text) != nil {
            return "VC-1"
        }
        return nil
    }

    public static func parseAudioFormat(_ text: String) -> String? {
        if firstMatch(#"\batmos\b"#, in: text) != nil {
            return "Atmos"
        }
        if firstMatch(#"truehd"#, in: text) != nil {
            return "TrueHD"
        }
        if firstMatch(#"dts[- ]?hd(\s*ma)?"#, in: text) != nil {
            return firstMatch(#"dts[- ]?hd\s*ma"#, in: text) != nil ? "DTS-HD MA" : "DTS-HD"
        }
        if firstMatch(#"\bdts\b"#, in: text) != nil {
            return "DTS"
        }
        if firstMatch(#"eac3|e-ac-3|\bddp\b|dd\+"#, in: text) != nil {
            return "EAC3"
        }
        if firstMatch(#"\bac3\b|dd5\.1"#, in: text) != nil {
            return "AC3"
        }
        if firstMatch(#"\baac\b"#, in: text) != nil {
            return "AAC"
        }
        if firstMatch(#"\bflac\b"#, in: text) != nil {
            return "FLAC"
        }
        if firstMatch(#"\bopus\b"#, in: text) != nil {
            return "Opus"
        }
        return nil
    }

    public static func parseSeeders(_ text: String) -> Int? {
        let patterns = [
            #"(?:👤|👥)\s*([0-9][0-9,]*)"#,
            #"\bS:\s*([0-9][0-9,]*)"#,
            #"\bseeders?\s*:?\s*([0-9][0-9,]*)"#
        ]
        for pattern in patterns {
            if let match = firstMatch(pattern, in: text, captureGroup: 1) {
                let digits = match.replacingOccurrences(of: ",", with: "")
                if let value = Int(digits) { return value }
            }
        }
        return nil
    }

    public static func parseSize(_ text: String) -> Int64? {
        let patterns = [
            #"💾\s*([0-9]+(?:[.,][0-9]+)?)\s*(TB|GB|MB|KB)"#,
            #"\b([0-9]+(?:[.,][0-9]+)?)\s*(TB|GB|MB|KB)\b"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, options: [], range: range),
                  match.numberOfRanges >= 3,
                  let valueRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text) else {
                continue
            }
            let numberText = String(text[valueRange]).replacingOccurrences(of: ",", with: ".")
            guard let value = Double(numberText) else { continue }
            let unit = String(text[unitRange]).uppercased()
            let multiplier: Double
            switch unit {
            case "TB": multiplier = 1_099_511_627_776
            case "GB": multiplier = 1_073_741_824
            case "MB": multiplier = 1_048_576
            case "KB": multiplier = 1_024
            default: continue
            }
            return Int64((value * multiplier).rounded())
        }
        return nil
    }

    public static func parseBytes(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Int64(trimmed) { return direct }
            return parseSize(trimmed)
        }
        return nil
    }

    private static func firstMatch(
        _ pattern: String,
        in text: String,
        captureGroup: Int = 0
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > captureGroup,
              let swiftRange = Range(match.range(at: captureGroup), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}
