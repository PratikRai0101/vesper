import Foundation

/// Chooses the Trailer from a Title's TMDB videos: YouTube site and type
/// Trailer only, official first. No Trailer means no button.
enum TrailerPicker {
    static func pick(from videos: [TitleVideo]) -> TitleVideo? {
        let candidates = videos.enumerated().filter { _, video in
            video.site.caseInsensitiveCompare("YouTube") == .orderedSame
                && video.type.caseInsensitiveCompare("Trailer") == .orderedSame
                && !video.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return candidates.sorted { lhs, rhs in
            if lhs.element.official != rhs.element.official {
                return lhs.element.official
            }
            let leftDate = lhs.element.publishedAt ?? ""
            let rightDate = rhs.element.publishedAt ?? ""
            if leftDate != rightDate { return leftDate > rightDate }
            return lhs.offset < rhs.offset
        }.first?.element
    }

    /// YouTube's privacy-enhanced embed address. Error 153 comes from loading
    /// it without a proper base URL, so `YouTubeEmbedView` always passes
    /// `embedBaseURL` to `loadHTMLString(_:baseURL:)`.
    static func embedURL(for key: String) -> URL? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(string: "https://www.youtube-nocookie.com/embed/\(escaped)?autoplay=1&playsinline=1&rel=0")
    }

    static let embedBaseURL = URL(string: "https://www.youtube-nocookie.com")!

    static func embedHTML(for key: String) -> String? {
        guard let url = embedURL(for: key) else { return nil }
        let source = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        return """
        <!doctype html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>
        html, body { margin: 0; padding: 0; height: 100%; background: #000; overflow: hidden; }
        iframe { position: absolute; inset: 0; width: 100%; height: 100%; border: 0; }
        </style>
        </head>
        <body>
        <iframe src="\(source)" title="Trailer"
          allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share"
          allowfullscreen></iframe>
        </body>
        </html>
        """
    }
}
