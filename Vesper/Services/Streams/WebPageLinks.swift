import Foundation

/// Remembers which kinds of direct links opened a web page instead of a video,
/// so later searches can rank them last. Stays on this device, keeps only the
/// host and first path component, and forgets a link kind after a week or as
/// soon as one of its links plays.
@MainActor
final class WebPageLinks {
    private let session: URLSession
    private let fileURL: URL
    private let now: () -> Date
    private var seen: [String: Date]
    private static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    private static let limit = 200

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        directory: URL,
        session: URLSession = URLSession(configuration: .ephemeral),
        now: @escaping () -> Date = Date.init
    ) {
        self.session = session
        self.fileURL = directory.appendingPathComponent("web-page-links.json")
        self.now = now
        self.seen = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
    }

    func contains(_ url: URL) -> Bool {
        guard let key = Self.key(for: url), let date = seen[key] else { return false }
        return now().timeIntervalSince(date) < Self.lifetime
    }

    func remember(_ url: URL) {
        // A network's block page can answer for any http address, which says
        // nothing about the link itself.
        guard url.scheme?.lowercased() == "https", let key = Self.key(for: url) else { return }
        seen[key] = now()
        seen = seen.filter { now().timeIntervalSince($0.value) < Self.lifetime }
        if seen.count > Self.limit {
            let newest = seen.sorted { $0.value > $1.value }.prefix(Self.limit)
            seen = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        save()
    }

    func forget(_ url: URL) {
        guard let key = Self.key(for: url), seen.removeValue(forKey: key) != nil else { return }
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? JSONEncoder().encode(seen).write(to: fileURL, options: .atomic)
    }

    static func key(for url: URL) -> String? {
        guard !url.isFileURL, let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let first = url.pathComponents.first { $0 != "/" } ?? ""
        return "\(host)/\(first)"
    }

    // MARK: - Checking a link

    /// Reads the start of `url` and reports whether it is a web page. Any
    /// doubt, including a failed request, counts as "no".
    func opensWebPage(_ url: URL, headers: [String: String]) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 8)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await session.bytes(for: request) else { return false }
        // A server may ignore the range and send the whole video.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
              type.hasPrefix("text/html") || type.hasPrefix("application/xhtml") else {
            return false
        }
        var start = Data()
        do {
            for try await byte in bytes {
                start.append(byte)
                if start.count >= 1024 { break }
            }
        } catch {
            return false
        }
        return Self.looksLikeHTML(start)
    }

    /// Some servers label playlists as HTML, so the text itself decides.
    nonisolated static func looksLikeHTML(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{FEFF}")))
            .lowercased()
        return text.hasPrefix("<") && !text.contains("<mpd")
    }
}
