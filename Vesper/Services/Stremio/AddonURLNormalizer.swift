import Foundation

/// Shared URL normalization for Stremio Addon manifest URLs and Plugin
/// Repository URLs. Handles `stremio://` links and configured Addon URLs that
/// contain unencoded characters such as pipes, spaces, or brackets.
public enum AddonURLNormalizer {
    /// Browser-like iPad Safari User-Agent used for Addon HTTP requests so
    /// Cloudflare-fronted Addons do not reject default `CFNetwork` traffic.
    public static let browserUserAgent = "Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// Rewrites `stremio://` to `https://`, trims whitespace, and safely
    /// percent-encodes characters that `URL(string:)` may reject.
    public static func normalize(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("stremio://") {
            trimmed = "https://" + trimmed.dropFirst("stremio://".count)
        }

        let lowered = trimmed.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else {
            return nil
        }

        let sanitized = encodeUnsafeCharacters(in: trimmed)
        if let url = URL(string: sanitized), url.host != nil {
            return url
        }
        if let components = URLComponents(string: sanitized),
           let url = components.url,
           url.host != nil {
            return url
        }
        return nil
    }

    /// Normalizes a raw Addon URL and guarantees a trailing `/manifest.json`
    /// path component while preserving its query string and fragment.
    public static func manifestURL(from raw: String) -> URL? {
        guard let url = normalize(raw) else { return nil }
        return normalizedManifestURL(url)
    }

    /// Appends `/manifest.json` when the URL does not already point at a
    /// manifest document.
    public static func normalizedManifestURL(_ url: URL) -> URL {
        if url.lastPathComponent == "manifest.json" {
            return url
        }
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var path = components.percentEncodedPath
            if path.isEmpty || path == "/" {
                path = "/manifest.json"
            } else if path.hasSuffix("/") {
                path += "manifest.json"
            } else {
                path += "/manifest.json"
            }
            components.percentEncodedPath = path
            if let normalized = components.url {
                return normalized
            }
        }
        return url.appendingPathComponent("manifest.json")
    }

    // MARK: - Percent-encoding

    private static let allowedCharacters = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~:/?#[]@!$&'()*+,;=%"))
    private static let allowedPathAndQueryCharacters = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~:/?#@!$&'()*+,;=%"))

    private static func encodeUnsafeCharacters(in string: String) -> String {
        guard let schemeRange = string.range(of: "://") else {
            return string.addingPercentEncoding(withAllowedCharacters: allowedPathAndQueryCharacters) ?? string
        }

        let authorityStart = schemeRange.upperBound
        let remainder = string[authorityStart...]
        let authorityEnd = remainder.firstIndex(where: { character in
            character == "/" || character == "?" || character == "#"
        }) ?? string.endIndex

        let prefix = String(string[..<authorityEnd])
        let suffix = String(string[authorityEnd...])

        let encodedPrefix = prefix.addingPercentEncoding(withAllowedCharacters: allowedCharacters) ?? prefix
        let encodedSuffix = suffix.addingPercentEncoding(withAllowedCharacters: allowedPathAndQueryCharacters) ?? suffix
        return encodedPrefix + encodedSuffix
    }
}
