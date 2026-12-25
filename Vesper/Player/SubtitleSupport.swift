import Foundation
import zlib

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
    public static let maximumDecompressedBytes = 16 * 1024 * 1024

    public static func parse(data: Data) -> [SubtitleCue] {
        parse(data: data, decompressionLimit: maximumDecompressedBytes)
    }

    static func parse(data: Data, decompressionLimit: Int) -> [SubtitleCue] {
        let raw: Data
        if data.count >= 2,
           data[data.startIndex] == 0x1F,
           data[data.index(after: data.startIndex)] == 0x8B {
            guard let inflated = gunzip(data, limit: max(0, decompressionLimit)) else {
                return []
            }
            raw = inflated
        } else {
            raw = data
        }
        guard let text = decodeText(raw) else { return [] }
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

    private static func decodeText(_ data: Data) -> String? {
        if data.startsWith([0xEF, 0xBB, 0xBF]) {
            return String(data: Data(data.dropFirst(3)), encoding: .utf8)
        }
        if data.startsWith([0xFF, 0xFE]) {
            return String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian)
                ?? String(data: data, encoding: .utf16)
        }
        if data.startsWith([0xFE, 0xFF]) {
            return String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian)
                ?? String(data: data, encoding: .utf16)
        }
        if let utf16 = utf16WithoutBOM(data) {
            return utf16
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        var converted: NSString?
        var usedLossy = ObjCBool(false)
        let detected = NSString.stringEncoding(
            for: data,
            encodingOptions: nil,
            convertedString: &converted,
            usedLossyConversion: &usedLossy
        )
        if detected != 0, let string = converted as String? {
            return string
        }
        return String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin2)
            ?? String(data: data, encoding: .windowsCP1251)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func utf16WithoutBOM(_ data: Data) -> String? {
        let sampleCount = min(data.count, 512)
        guard sampleCount >= 4 else { return nil }
        let sample = Array(data.prefix(sampleCount))
        var evenNuls = 0
        var oddNuls = 0
        var index = 0
        while index + 1 < sample.count {
            if sample[index] == 0 { evenNuls += 1 }
            if sample[index + 1] == 0 { oddNuls += 1 }
            index += 2
        }
        let pairs = sampleCount / 2
        if oddNuls * 3 >= pairs && evenNuls == 0 {
            return String(data: data, encoding: .utf16LittleEndian)
        }
        if evenNuls * 3 >= pairs && oddNuls == 0 {
            return String(data: data, encoding: .utf16BigEndian)
        }
        return nil
    }

    private static func gunzip(_ data: Data, limit: Int) -> Data? {
        var stream = z_stream()
        let result = inflateInit2_(
            &stream,
            15 + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard result == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 32 * 1024)
        var status: Int32 = Z_OK
        data.withUnsafeBytes { rawBuffer in
            guard let input = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: input)
            stream.avail_in = uInt(data.count)
            while true {
                var produced = 0
                chunk.withUnsafeMutableBytes { outBuffer in
                    stream.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outBuffer.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    produced = outBuffer.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    if output.count + produced > limit {
                        status = Z_MEM_ERROR
                        return
                    }
                    output.append(contentsOf: chunk[0..<produced])
                }
                if status == Z_STREAM_END || status == Z_MEM_ERROR {
                    return
                }
                if status != Z_OK && status != Z_BUF_ERROR {
                    return
                }
                if stream.avail_in == 0 && produced == 0 {
                    return
                }
            }
        }
        guard status == Z_STREAM_END else { return nil }
        return output
    }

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
        var cues: [SubtitleCue] = []
        var index = 0
        var skippingBlock = false
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                skippingBlock = false
                index += 1
                continue
            }
            if isWebVTT {
                let upper = trimmed.uppercased()
                if upper.hasPrefix("WEBVTT") {
                    index += 1
                    continue
                }
                if upper.hasPrefix("NOTE") || upper.hasPrefix("STYLE") || upper.hasPrefix("REGION") {
                    skippingBlock = true
                    index += 1
                    continue
                }
            }
            if skippingBlock {
                index += 1
                continue
            }
            guard trimmed.contains("-->"),
                  let (start, end) = parseTimingLine(trimmed),
                  end > start else {
                index += 1
                continue
            }
            var payload: [String] = []
            var next = index + 1
            while next < lines.count {
                let line = lines[next]
                let lineTrimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if lineTrimmed.isEmpty || lineTrimmed.contains("-->") {
                    break
                }
                payload.append(line)
                next += 1
            }
            let text = stripTags(payload.joined(separator: "\n"))
            if !text.isEmpty {
                let cue = SubtitleCue(startTime: start, endTime: end, text: text)
                if cue.isValid {
                    cues.append(cue)
                }
            }
            index = next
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

/// Decides which Stream headers may accompany an external subtitle download:
/// only when the subtitle URL lives on the same host as the Stream itself.
public enum SubtitleHeaderPolicy {
    public static func headers(
        for subtitleURL: URL,
        streamURL: URL?,
        streamHeaders: [String: String]
    ) -> [String: String] {
        guard !streamHeaders.isEmpty,
              let streamHost = streamURL?.host?.lowercased(),
              !streamHost.isEmpty,
              let subtitleHost = subtitleURL.host?.lowercased(),
              streamHost == subtitleHost else {
            return [:]
        }
        return streamHeaders
    }
}

private extension Data {
    func startsWith(_ prefix: [UInt8]) -> Bool {
        guard count >= prefix.count else { return false }
        return self.prefix(prefix.count).elementsEqual(prefix)
    }
}

extension SubtitleStyle {
    private static let savedStyleKey = "vesper.subtitleStyle"

    /// The size and look chosen last time. Timing belongs to one video, so it
    /// always starts at zero.
    static func saved(in defaults: UserDefaults = .standard) -> SubtitleStyle {
        guard let data = defaults.data(forKey: savedStyleKey),
              var style = try? JSONDecoder().decode(SubtitleStyle.self, from: data) else {
            return SubtitleStyle()
        }
        style.delaySeconds = 0
        return style
    }

    func save(in defaults: UserDefaults = .standard) {
        var style = self
        style.delaySeconds = 0
        guard let data = try? JSONEncoder().encode(style) else { return }
        defaults.set(data, forKey: Self.savedStyleKey)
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
    public var isImage: Bool
    public var isForced: Bool
    public var isHearingImpaired: Bool

    public init(
        id: String,
        name: String,
        language: String? = nil,
        isEmbedded: Bool = true,
        externalURL: URL? = nil,
        isImage: Bool = false,
        isForced: Bool = false,
        isHearingImpaired: Bool = false
    ) {
        self.id = id
        self.name = name
        self.language = language
        self.isEmbedded = isEmbedded
        self.externalURL = externalURL
        self.isImage = isImage
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case language
        case isEmbedded
        case externalURL
        case isImage
        case isForced
        case isHearingImpaired
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        isEmbedded = try container.decodeIfPresent(Bool.self, forKey: .isEmbedded) ?? true
        externalURL = try container.decodeIfPresent(URL.self, forKey: .externalURL)
        isImage = try container.decodeIfPresent(Bool.self, forKey: .isImage) ?? false
        isForced = try container.decodeIfPresent(Bool.self, forKey: .isForced) ?? false
        isHearingImpaired = try container.decodeIfPresent(Bool.self, forKey: .isHearingImpaired) ?? false
    }
}
