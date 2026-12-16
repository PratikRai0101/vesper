import CryptoKit
import Foundation

/// Actor-backed response cache for TMDB requests with an in-memory layer and
/// a size-bounded persistent disk layer in Caches. Fresh entries are served
/// directly; stale entries (up to `staleTTL`) are only used when the network
/// request fails. File names are SHA-256 hashes of the cache key and file
/// contents never include API keys or tokens.
public actor TMDBResponseCache {
    private struct Entry {
        let data: Data
        let storedAt: Date
    }

    private struct DiskEnvelope: Codable {
        let storedAt: Date
        let payload: String
    }

    public let ttl: TimeInterval
    public let staleTTL: TimeInterval
    public let maxDiskBytes: Int
    private let diskDirectory: URL?
    private let nowProvider: @Sendable () -> Date
    private var storage: [String: Entry] = [:]

    public init(
        ttl: TimeInterval = 6 * 60 * 60,
        staleTTL: TimeInterval = 14 * 24 * 60 * 60,
        maxDiskBytes: Int = 20 * 1024 * 1024,
        diskDirectory: URL? = TMDBResponseCache.defaultDiskDirectory(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.staleTTL = staleTTL
        self.maxDiskBytes = max(0, maxDiskBytes)
        self.diskDirectory = diskDirectory
        self.nowProvider = nowProvider
    }

    public static func defaultDiskDirectory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return caches.appendingPathComponent("TMDBResponseCache", isDirectory: true)
    }

    /// Returns entry data when it is younger than `maxAge` (or `ttl`).
    public func freshData(for key: String, maxAge: TimeInterval? = nil) -> Data? {
        let limit = max(0, maxAge ?? ttl)
        let now = nowProvider()
        if let entry = storage[key] {
            return age(of: entry, now: now) <= limit ? entry.data : nil
        }
        guard let diskEntry = loadFromDisk(key: key) else { return nil }
        if age(of: diskEntry, now: now) <= limit {
            storage[key] = diskEntry
            return diskEntry.data
        }
        return nil
    }

    /// Returns entry data when it is younger than `maxAge` (or `staleTTL`).
    /// Callers use this only after the network request failed.
    public func staleData(for key: String, maxAge: TimeInterval? = nil) -> Data? {
        let limit = max(0, maxAge ?? staleTTL)
        let now = nowProvider()
        if let entry = storage[key] {
            if age(of: entry, now: now) <= limit {
                return entry.data
            }
            storage.removeValue(forKey: key)
        }
        guard let diskEntry = loadFromDisk(key: key) else { return nil }
        if age(of: diskEntry, now: now) <= limit {
            storage[key] = diskEntry
            return diskEntry.data
        }
        removeDiskFile(key: key)
        return nil
    }

    public func store(_ data: Data, for key: String) {
        guard ttl > 0 else { return }
        let now = nowProvider()
        storage[key] = Entry(data: data, storedAt: now)

        guard let directory = diskDirectory else { return }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return
        }
        let envelope = DiskEnvelope(storedAt: now, payload: data.base64EncodedString())
        guard let encoded = try? JSONEncoder().encode(envelope) else { return }
        let url = diskFileURL(for: key, in: directory)
        do {
            try encoded.write(to: url, options: [.atomic])
        } catch {
            return
        }
        pruneDisk(in: directory, keeping: url.lastPathComponent, now: now)
    }

    public func removeData(for key: String) {
        storage.removeValue(forKey: key)
        removeDiskFile(key: key)
    }

    public func removeAll() {
        storage.removeAll()
        guard let directory = diskDirectory else { return }
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in urls where url.lastPathComponent.hasSuffix(Self.fileSuffix) {
            try? fileManager.removeItem(at: url)
        }
    }

    // MARK: - Disk helpers

    private static let fileSuffix = ".cache.json"

    private func age(of entry: Entry, now: Date) -> TimeInterval {
        now.timeIntervalSince(entry.storedAt)
    }

    private func diskFileURL(for key: String, in directory: URL) -> URL {
        let digest = Self.sha256Hex(key)
        return directory.appendingPathComponent(digest + Self.fileSuffix, isDirectory: false)
    }

    private func removeDiskFile(key: String) {
        guard let directory = diskDirectory else { return }
        let url = diskFileURL(for: key, in: directory)
        try? FileManager.default.removeItem(at: url)
    }

    private func loadFromDisk(key: String) -> Entry? {
        guard let directory = diskDirectory else { return nil }
        let url = diskFileURL(for: key, in: directory)
        let fileManager = FileManager.default
        guard let raw = try? Data(contentsOf: url) else { return nil }
        guard let envelope = try? JSONDecoder().decode(DiskEnvelope.self, from: raw),
              let data = Data(base64Encoded: envelope.payload),
              Self.isValidJSONObject(data) else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        return Entry(data: data, storedAt: envelope.storedAt)
    }

    private func pruneDisk(in directory: URL, keeping keptFileName: String, now: Date) {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var files: [(url: URL, modified: Date, size: Int)] = []
        for url in urls where url.lastPathComponent.hasSuffix(Self.fileSuffix) {
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
                continue
            }
            let modified = (attributes[.modificationDate] as? Date) ?? Date.distantPast
            if now.timeIntervalSince(modified) > staleTTL + 3600 {
                try? fileManager.removeItem(at: url)
                continue
            }
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            files.append((url, modified, size))
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > maxDiskBytes else { return }
        let ordered = files.sorted { lhs, rhs in
            if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }
        for file in ordered {
            if total <= maxDiskBytes { break }
            if file.url.lastPathComponent == keptFileName { continue }
            do {
                try fileManager.removeItem(at: file.url)
                total -= file.size
            } catch {
                continue
            }
        }
    }

    private static func isValidJSONObject(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return object is [String: Any]
    }

    static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
