import Foundation

/// Plain-language outcomes for a direct Download link that cannot be saved as
/// a video. Shared by the background transfer delegate and the manager.
public enum DirectDownloadWireFailure: Sendable, Equatable {
    /// 401, 403, 404, or 410: a signed link that expired or is otherwise gone.
    case expiredLink(Int)
    case httpStatus(Int)
    case hlsPlaylist
    case webPage
    case jsonBody
    case emptyFile

    public var message: String {
        switch self {
        case .expiredLink:
            return "The download link has expired."
        case .httpStatus(let code):
            return "The server returned HTTP status \(code)."
        case .hlsPlaylist:
            return "HLS playlists can't be downloaded. Choose a direct video Stream instead."
        case .webPage:
            return "This link opened a web page instead of a video. Choose another Stream."
        case .jsonBody:
            return "This link returned data instead of a video. Choose another Stream."
        case .emptyFile:
            return "The server returned an empty file. Choose another Stream."
        }
    }
}

/// File naming, response validation, and free-space checks for direct
/// Downloads. Pure helpers so they can be exercised without a network.
public enum DirectDownloadRules {
    // MARK: - HLS and response validation

    public static func isHLSURL(_ url: URL) -> Bool {
        url.path.lowercased().hasSuffix(".m3u8")
    }

    public static func isHLSContentType(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let type = raw.split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return type.contains("mpegurl") || type.contains("m3u8")
            || type == "application/vnd.apple.mpegurl"
    }

    /// Refuses an HLS playlist before a task is created.
    public static func preflightError(for url: URL) -> DirectDownloadWireFailure? {
        isHLSURL(url) ? .hlsPlaylist : nil
    }

    /// Checks the first response. Status errors and HLS are refused early;
    /// HTML/JSON bodies are confirmed once the finished body is available.
    public static func classifyResponse(
        statusCode: Int,
        url: URL,
        contentType: String?
    ) -> DirectDownloadWireFailure? {
        if [401, 403, 404, 410].contains(statusCode) {
            return .expiredLink(statusCode)
        }
        if !(200...299).contains(statusCode) {
            return .httpStatus(statusCode)
        }
        if isHLSContentType(contentType) || isHLSURL(url) {
            return .hlsPlaylist
        }
        return nil
    }

    /// Sniffs the start of a finished body. Uses `WebPageLinks.looksLikeHTML`
    /// so Downloads and playback agree on what a web page looks like.
    public static func validateFinishedFile(at url: URL) -> DirectDownloadWireFailure? {
        let fileManager = FileManager.default
        let size = ((try? fileManager.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        if size == 0 {
            return .emptyFile
        }
        let handle = try? FileHandle(forReadingFrom: url)
        defer { try? handle?.close() }
        let data = (try? handle?.read(upToCount: 1024)) ?? Data()
        return validateBody(data)
    }

    public static func validateBody(_ data: Data) -> DirectDownloadWireFailure? {
        guard !data.isEmpty else { return .emptyFile }
        if WebPageLinks.looksLikeHTML(data) {
            return .webPage
        }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{FEFF}")))
        if text.hasPrefix("{") || text.hasPrefix("[") {
            return .jsonBody
        }
        return nil
    }

    // MARK: - File naming

    /// Content-Disposition filename, then MIME type, then URL, then the Stream
    /// name; `mkv` is the fallback for video data.
    public static func resolvedFileName(
        response: HTTPURLResponse?,
        url: URL,
        displayName: String,
        streamTitle: String?
    ) -> String {
        let headers = response?.allHeaderFields ?? [:]
        let contentDisposition = headerValue("Content-Disposition", in: headers)
        let contentType = response?.value(forHTTPContentType: "Content-Type")
            ?? headerValue("Content-Type", in: headers)

        let dispositionName = contentDisposition.flatMap(parseContentDispositionFilename)
        let dispositionExtension = dispositionName.flatMap(videoExtension(of:))
        let mimeExtension = extensionForMIME(contentType)
        let urlExtension = videoExtension(of: url.lastPathComponent)
        let streamExtension = [streamTitle, displayName]
            .compactMap { $0 }
            .compactMap(videoExtension(of:))
            .first
        let resolvedExtension = dispositionExtension
            ?? mimeExtension
            ?? urlExtension
            ?? streamExtension
            ?? "mkv"

        let base: String
        if let dispositionName, !dispositionName.isEmpty {
            base = sanitized(stem(of: sanitized(dispositionName)))
        } else if let urlName = url.lastPathComponent.removingPercentEncoding, !urlName.isEmpty, urlName != "/" {
            base = sanitized(stem(of: sanitized(urlName)))
        } else {
            base = sanitized(stem(of: sanitized(displayName)))
        }
        let fallbackBase = base.isEmpty ? "download" : base
        let suffix = ".\(resolvedExtension)"
        let maxBaseLength = max(1, 120 - suffix.count)
        return String(fallbackBase.prefix(maxBaseLength)) + suffix
    }

    public static func parseContentDispositionFilename(_ header: String) -> String? {
        // RFC 5987 extended value wins over the plain parameter.
        if let extended = firstMatch(
            in: header,
            pattern: #"filename\*\s*=\s*([^;]+)"#,
            caseInsensitive: true
        ) {
            var value = extended.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if let separator = value.firstIndex(of: "'") {
                let charset = String(value[..<separator])
                let rest = value[value.index(after: separator)...]
                if let second = rest.firstIndex(of: "'") {
                    let encoded = String(rest[rest.index(after: second)...])
                    if let decoded = encoded.removingPercentEncoding,
                       !decoded.isEmpty {
                        value = decoded
                    } else if charset.lowercased().isEmpty == false {
                        value = encoded
                    }
                }
            }
            let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        if let quoted = firstMatch(
            in: header,
            pattern: #"filename\s*=\s*"((?:[^"\\]|\\.)*)""#,
            caseInsensitive: true
        ) {
            let unescaped = quoted
                .replacingOccurrences(of: #"\""#, with: "\"")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !unescaped.isEmpty { return unescaped }
        }
        if let bare = firstMatch(
            in: header,
            pattern: #"filename\s*=\s*([^;"]+)"#,
            caseInsensitive: true
        ) {
            let cleaned = bare.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    public static func extensionForMIME(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let type = raw.split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        switch type {
        case "video/x-matroska", "video/matroska", "application/x-matroska":
            return "mkv"
        case "video/mp4":
            return "mp4"
        case "video/x-m4v", "video/m4v":
            return "m4v"
        case "video/quicktime":
            return "mov"
        case "video/webm":
            return "webm"
        case "video/x-msvideo", "video/avi", "video/msvideo":
            return "avi"
        case "video/mp2t":
            return "ts"
        default:
            return nil
        }
    }

    public static func videoExtension(of name: String) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        return TorrentFileSelector.videoExtensions.contains(ext) ? ext : nil
    }

    // MARK: - Free space

    public static func availableDiskBytes(at directory: URL) -> Int64? {
        // The folder may not exist yet (nothing streamed or downloaded so
        // far); its nearest existing parent is on the same volume.
        var folder = directory.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder.deleteLastPathComponent()
        }
        let values = try? folder.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        )
        // The first figure counts space iPadOS can clear by itself, but it
        // reads 0 where the system doesn't work it out.
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    public static func spaceFailureMessage(requiredBytes: Int64, availableBytes: Int64) -> String? {
        guard requiredBytes > 0, availableBytes >= 0, requiredBytes > availableBytes else {
            return nil
        }
        let missing = requiredBytes - availableBytes
        return "Not enough free space. Free up \(VesperFormat.bytes(missing)) more to start this Download."
    }

    // MARK: - Helpers

    private static func headerValue(_ name: String, in headers: [AnyHashable: Any]) -> String? {
        for (key, value) in headers {
            if let key = key as? String, key.caseInsensitiveCompare(name) == .orderedSame {
                return value as? String
            }
        }
        return nil
    }

    private static func sanitized(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        var result = ""
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if scalar == " " {
                result.append("-")
            } else {
                result.append("_")
            }
        }
        return result
    }

    private static func stem(of name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return name }
        return (name as NSString).deletingPathExtension
    }

    private static func firstMatch(
        in text: String,
        pattern: String,
        caseInsensitive: Bool
    ) -> String? {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options),
              let match = expression.firstMatch(
                  in: text,
                  range: NSRange(text.startIndex..., in: text)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}

private extension HTTPURLResponse {
    func value(forHTTPContentType name: String) -> String? {
        value(forHTTPHeaderField: name)
    }
}
