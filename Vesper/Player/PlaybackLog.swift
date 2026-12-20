import Foundation

/// A short local record of how playback went, for finding out why a Stream
/// failed on a device. Never leaves the iPad and never holds an address,
/// header, or error text, since those can carry access tokens.
actor PlaybackLog {
    struct Event: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case load, playing, error, reconnect, stalled, webPage, engineRestarted, close
        }

        var time = Date()
        var build = PlaybackLog.appBuild
        var kind: Kind
        /// `torrent`, `direct`, or `file`.
        var source: String
        /// Host of a direct link, without path or port.
        var host: String?
        var error: String?
        var errorCode: Int?
        var secondsSinceLoad: Double?
        var torrentState: String?
        var peers: Int?
        var downloadSpeedBps: Int64?
        var progress: Double?
    }

    static let appBuild = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleVersion"
    ) as? String ?? "?"
    private static let limit = 200

    nonisolated let fileURL: URL
    private let writeDelay: Duration
    private var events: [Event]?
    private var pendingWrite: Task<Void, Never>?

    init(directory: URL, writeDelay: Duration = .seconds(2)) {
        self.fileURL = directory.appendingPathComponent("playback-log.json")
        self.writeDelay = writeDelay
    }

    func record(_ event: Event) {
        var all = events ?? load()
        all.append(event)
        events = Array(all.suffix(Self.limit))
        guard pendingWrite == nil else { return }
        pendingWrite = Task { [weak self, writeDelay] in
            try? await Task.sleep(for: writeDelay)
            await self?.write()
        }
    }

    func write() {
        pendingWrite = nil
        guard let events else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? encoder.encode(events).write(to: fileURL, options: .atomic)
    }

    func load() -> [Event] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: fileURL))
            .flatMap { try? decoder.decode([Event].self, from: $0) } ?? []
    }
}
