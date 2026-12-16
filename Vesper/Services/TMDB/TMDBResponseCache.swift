import Foundation

/// Lightweight actor-backed in-memory response cache for TMDB requests so
/// short network blips do not blank out loaded shelves or Title details.
public actor TMDBResponseCache {
    private struct Entry {
        let data: Data
        let expiresAt: Date
    }

    public let ttl: TimeInterval
    private let nowProvider: @Sendable () -> Date
    private var storage: [String: Entry] = [:]

    public init(
        ttl: TimeInterval = 15 * 60,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.nowProvider = nowProvider
    }

    public func data(for key: String) -> Data? {
        guard let entry = storage[key] else { return nil }
        if entry.expiresAt <= nowProvider() {
            storage.removeValue(forKey: key)
            return nil
        }
        return entry.data
    }

    public func store(_ data: Data, for key: String) {
        guard ttl > 0 else { return }
        storage[key] = Entry(
            data: data,
            expiresAt: nowProvider().addingTimeInterval(ttl)
        )
    }

    public func removeAll() {
        storage.removeAll()
    }
}
