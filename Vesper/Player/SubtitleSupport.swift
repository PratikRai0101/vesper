import Foundation

/// User-tunable subtitle presentation and timing style for the player.
public struct SubtitleStyle: Codable, Sendable, Equatable, Hashable {
    public static let minimumDelay: Double = -15.0
    public static let maximumDelay: Double = 15.0
    public static let delayStep: Double = 0.5

    public var fontSize: Double
    public var textColorHex: String
    public var backgroundOpacity: Double
    public var bottomMargin: Double
    public var isBold: Bool

    private var storedDelaySeconds: Double

    /// Positive values delay subtitles; negative values show them earlier.
    public var delaySeconds: Double {
        get { storedDelaySeconds }
        set { storedDelaySeconds = Self.clampedDelay(newValue) }
    }

    public init(
        fontSize: Double = 24,
        textColorHex: String = "#FFFFFF",
        backgroundOpacity: Double = 0.55,
        bottomMargin: Double = 36,
        isBold: Bool = false,
        delaySeconds: Double = 0.0
    ) {
        self.fontSize = fontSize
        self.textColorHex = textColorHex
        self.backgroundOpacity = backgroundOpacity
        self.bottomMargin = bottomMargin
        self.isBold = isBold
        self.storedDelaySeconds = Self.clampedDelay(delaySeconds)
    }

    /// Nudges the subtitle timing offset by `delta` seconds (typically +/-0.5s)
    /// and clamps the result to `-15.0...15.0`.
    public mutating func adjustDelay(by delta: Double) {
        delaySeconds = delaySeconds + delta
    }

    public static func clampedDelay(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(maximumDelay, max(minimumDelay, value))
    }

    private enum CodingKeys: String, CodingKey {
        case fontSize
        case textColorHex
        case backgroundOpacity
        case bottomMargin
        case isBold
        case delaySeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 24
        textColorHex = try container.decodeIfPresent(String.self, forKey: .textColorHex) ?? "#FFFFFF"
        backgroundOpacity = try container.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 0.55
        bottomMargin = try container.decodeIfPresent(Double.self, forKey: .bottomMargin) ?? 36
        isBold = try container.decodeIfPresent(Bool.self, forKey: .isBold) ?? false
        let decodedDelay = try container.decodeIfPresent(Double.self, forKey: .delaySeconds) ?? 0.0
        storedDelaySeconds = Self.clampedDelay(decodedDelay)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(textColorHex, forKey: .textColorHex)
        try container.encode(backgroundOpacity, forKey: .backgroundOpacity)
        try container.encode(bottomMargin, forKey: .bottomMargin)
        try container.encode(isBold, forKey: .isBold)
        try container.encode(storedDelaySeconds, forKey: .delaySeconds)
    }
}

/// A single timed subtitle cue parsed from an `.srt` or WebVTT document.
public struct SubtitleCue: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var text: String

    public var id: String {
        let startMS = Int((startTime * 1000).rounded())
        let endMS = Int((endTime * 1000).rounded())
        return "\(startMS)-\(endMS):\(text)"
    }

    public var isValid: Bool {
        startTime >= 0 && endTime > startTime && !text.isEmpty
    }

    public init(startTime: TimeInterval, endTime: TimeInterval, text: String) {
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
    }
}

/// Parses `.srt` and WebVTT subtitle documents, strips presentation tags, and
/// resolves active cues for a playback time plus timing offset.
public enum SubtitleParser {
    public static func parse(data: Data) -> [SubtitleCue] {
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }
        return parse(text)
    }

    public static func parse(_ content: String) -> [SubtitleCue] {
        let normalized = normalizeLineEndings(content)
        let trimmedStart = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedStart.uppercased().hasPrefix("WEBVTT") {
            return parseWebVTT(normalized)
        }
        return parseSRT(normalized)
    }

    public static func parseSRT(_ content: String) -> [SubtitleCue] {
        parseBlocks(normalizeLineEndings(content), isWebVTT: false)
    }

    public static func parseWebVTT(_ content: String) -> [SubtitleCue] {
        parseBlocks(normalizeLineEndings(content), isWebVTT: true)
    }

    /// Returns every cue active at `time`, accounting for `delaySeconds`.
    /// Positive delays push cues later: the lookup time is `time - delaySeconds`.
    public static func activeCues(
        in cues: [SubtitleCue],
        at time: TimeInterval,
        delaySeconds: Double = 0
    ) -> [SubtitleCue] {
        let effectiveTime = time - SubtitleStyle.clampedDelay(delaySeconds)
        guard effectiveTime.isFinite else { return [] }
        return cues
            .filter { cue in
                cue.isValid && effectiveTime >= cue.startTime && effectiveTime < cue.endTime
            }
            .sorted { lhs, rhs in
                if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
                return lhs.endTime < rhs.endTime
            }
    }

    public static func activeText(
        in cues: [SubtitleCue],
        at time: TimeInterval,
        delaySeconds: Double = 0
    ) -> String? {
        let active = activeCues(in: cues, at: time, delaySeconds: delaySeconds)
        guard !active.isEmpty else { return nil }
        return active.map(\.text).joined(separator: "\n")
    }

    /// Removes HTML/WebVTT tags and ASS override blocks and decodes common
    /// entities from a cue payload.
    public static func stripTags(_ raw: String) -> String {
        var text = raw
        text = replacing(pattern: #"\{[^}]*\}"#, in: text, with: "")
        text = text.replacingOccurrences(of: "\\N", with: "\n")
        text = text.replacingOccurrences(of: "\\n", with: "\n")
        text = text.replacingOccurrences(of: "\\h", with: " ")
        text = replacing(pattern: #"<[^>]+>"#, in: text, with: "")
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Parsing internals

    private static func normalizeLineEndings(_ content: String) -> String {
        var text = content
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")
        return text
    }

    private static func parseBlocks(_ content: String, isWebVTT: Bool) -> [SubtitleCue] {
        let lines = content.components(separatedBy: "\n")
        var blocks: [[String]] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            blocks.append(current)
        }

        var cues: [SubtitleCue] = []
        for block in blocks {
            let firstTrimmed = block.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let upper = firstTrimmed.uppercased()
            if isWebVTT, upper.hasPrefix("WEBVTT") || upper.hasPrefix("NOTE")
                || upper.hasPrefix("STYLE") || upper.hasPrefix("REGION") {
                continue
            }
            guard let timingIndex = block.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }
            let timingLine = block[timingIndex]
            guard let (start, end) = parseTimingLine(timingLine), end > start else {
                continue
            }
            let payloadLines = block[(timingIndex + 1)...]
            let joined = payloadLines.joined(separator: "\n")
            let text = stripTags(joined)
            guard !text.isEmpty else { continue }
            let cue = SubtitleCue(startTime: start, endTime: end, text: text)
            if cue.isValid {
                cues.append(cue)
            }
        }
        return cues.sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            return lhs.endTime < rhs.endTime
        }
    }

    private static func parseTimingLine(_ line: String) -> (TimeInterval, TimeInterval)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count >= 2 else { return nil }
        let startToken = parts[0]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
            .last
            .map(String.init) ?? ""
        // WebVTT cue settings may follow the end timestamp separated by spaces.
        let endToken = parts[1]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
            .first
            .map(String.init) ?? ""
        guard let start = parseTimestamp(startToken), let end = parseTimestamp(endToken) else {
            return nil
        }
        return (start, end)
    }

    private static func parseTimestamp(_ raw: String) -> TimeInterval? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty else { return nil }
        let components = cleaned.split(separator: ":").map(String.init)
        let seconds: Double
        switch components.count {
        case 3:
            guard let hours = Double(components[0]),
                  let minutes = Double(components[1]),
                  let secs = Double(components[2]) else {
                return nil
            }
            seconds = hours * 3600 + minutes * 60 + secs
        case 2:
            guard let minutes = Double(components[0]),
                  let secs = Double(components[1]) else {
                return nil
            }
            seconds = minutes * 60 + secs
        case 1:
            guard let secs = Double(components[0]) else { return nil }
            seconds = secs
        default:
            return nil
        }
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private static func replacing(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: replacement
        )
    }
}

/// An audio or subtitle track exposed by the player: either embedded in the
/// media container or fetched from an external subtitle URL.
public struct PlayerTrack: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var language: String?
    public var isEmbedded: Bool
    public var externalURL: URL?

    public init(
        id: String,
        name: String,
        language: String? = nil,
        isEmbedded: Bool = true,
        externalURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.language = language
        self.isEmbedded = isEmbedded
        self.externalURL = externalURL
    }
}
