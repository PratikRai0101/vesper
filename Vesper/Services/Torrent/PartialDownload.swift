import Foundation

/// The unfinished file of one direct Download, plus a small list of which bytes
/// of it are already saved. Both live in the Download's own folder, so deleting
/// the Download clears them, and nothing else (a pause, an expired link, an app
/// update, a force-quit) does.
///
/// Not thread-safe: the transport uses it on one queue.
final class PartialDownload {
    struct Progress: Equatable {
        var savedBytes: Int64
        var totalBytes: Int64
    }

    private struct Manifest: Codable {
        var totalBytes: Int64
        var ranges: [ByteSpan]
        var contentType: String?
        var contentDisposition: String?
    }

    struct ByteSpan: Codable, Equatable {
        /// First byte.
        var from: Int64
        /// One past the last byte.
        var to: Int64
    }

    static let fileName = ".partial-video"
    static let manifestName = ".partial-video.json"

    let directory: URL
    private var manifest: Manifest
    private var handle: FileHandle?

    var totalBytes: Int64 { manifest.totalBytes }
    var contentType: String? { manifest.contentType }
    var contentDisposition: String? { manifest.contentDisposition }
    var spans: [ByteSpan] { manifest.ranges }
    var savedBytes: Int64 { manifest.ranges.reduce(0) { $0 + $1.to - $1.from } }
    var isComplete: Bool { firstGap == nil }
    var fileURL: URL { directory.appendingPathComponent(Self.fileName, isDirectory: false) }

    /// The first stretch that still has to be downloaded.
    var firstGap: ByteSpan? { gaps.first }

    var gaps: [ByteSpan] {
        var result: [ByteSpan] = []
        var position: Int64 = 0
        for span in manifest.ranges {
            if span.from > position { result.append(ByteSpan(from: position, to: span.from)) }
            position = span.to
        }
        if position < manifest.totalBytes {
            result.append(ByteSpan(from: position, to: manifest.totalBytes))
        }
        return result
    }

    private init(directory: URL, manifest: Manifest) {
        self.directory = directory
        self.manifest = manifest
    }

    deinit {
        try? handle?.close()
    }

    /// Starts an empty partial file, replacing any earlier one.
    static func create(
        in directory: URL,
        totalBytes: Int64,
        contentType: String?,
        contentDisposition: String?
    ) throws -> PartialDownload {
        remove(in: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = PartialDownload(
            directory: directory,
            manifest: Manifest(
                totalBytes: totalBytes,
                ranges: [],
                contentType: contentType,
                contentDisposition: contentDisposition
            )
        )
        guard FileManager.default.createFile(
            atPath: partial.fileURL.path,
            contents: nil,
            attributes: [.protectionKey: DirectDownloadStore.fileProtection]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try partial.save()
        excludeFromBackup(partial.fileURL)
        excludeFromBackup(directory.appendingPathComponent(manifestName, isDirectory: false))
        return partial
    }

    /// Reads back an unfinished file. Returns nil if there is none, or if the
    /// file is shorter than its list of saved bytes says.
    static func load(in directory: URL) -> PartialDownload? {
        let manifestURL = directory.appendingPathComponent(manifestName, isDirectory: false)
        let fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL),
              var manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.totalBytes > 0,
              let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
        manifest.ranges = merged(manifest.ranges)
        guard (manifest.ranges.first?.from ?? 0) >= 0,
              (manifest.ranges.last?.to ?? 0) <= min(size, manifest.totalBytes) else { return nil }
        return PartialDownload(directory: directory, manifest: manifest)
    }

    static func progress(in directory: URL) -> Progress? {
        guard let partial = load(in: directory), partial.savedBytes > 0 else { return nil }
        return Progress(savedBytes: partial.savedBytes, totalBytes: partial.totalBytes)
    }

    static func remove(in directory: URL) {
        for name in [fileName, manifestName] {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(name, isDirectory: false)
            )
        }
    }

    func write(_ data: Data, at offset: Int64) throws {
        guard !data.isEmpty else { return }
        let handle = try openHandle()
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
        let added = ByteSpan(from: offset, to: offset + Int64(data.count))
        if let last = manifest.ranges.last, last.to == added.from {
            manifest.ranges[manifest.ranges.count - 1].to = added.to
        } else {
            manifest.ranges = Self.merged(manifest.ranges + [added])
        }
    }

    /// Copies a finished background part into its place.
    func write(contentsOf url: URL, at offset: Int64) throws {
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        var position = offset
        while let piece = try source.read(upToCount: 1 << 20), !piece.isEmpty {
            try write(piece, at: position)
            position += Int64(piece.count)
        }
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        let handle = try openHandle()
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }

    /// How many saved bytes sit directly before `offset`.
    func savedRun(before offset: Int64) -> Int64 {
        guard let span = manifest.ranges.first(where: { $0.to == offset }) else { return 0 }
        return span.to - span.from
    }

    /// The bytes go to disk before the list that vouches for them.
    func save() throws {
        try handle?.synchronize()
        let data = try JSONEncoder().encode(manifest)
        let url = directory.appendingPathComponent(Self.manifestName, isDirectory: false)
        // Atomic writes replace the file, so the backup flag is set each time.
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes(
            [.protectionKey: DirectDownloadStore.fileProtection],
            ofItemAtPath: url.path
        )
        Self.excludeFromBackup(url)
    }

    func close() {
        try? save()
        try? handle?.close()
        handle = nil
    }

    /// Gives the finished video its real name and clears the list.
    func finish(as finalURL: URL) throws {
        try handle?.synchronize()
        try handle?.close()
        handle = nil
        if FileManager.default.fileExists(atPath: finalURL.path) {
            try FileManager.default.removeItem(at: finalURL)
        }
        try FileManager.default.moveItem(at: fileURL, to: finalURL)
        Self.remove(in: directory)
    }

    /// Drops everything saved so far.
    func discard() {
        try? handle?.close()
        handle = nil
        Self.remove(in: directory)
    }

    private func openHandle() throws -> FileHandle {
        if let handle { return handle }
        let opened = try FileHandle(forUpdating: fileURL)
        handle = opened
        return opened
    }

    private static func merged(_ spans: [ByteSpan]) -> [ByteSpan] {
        var result: [ByteSpan] = []
        for span in spans.filter({ $0.to > $0.from }).sorted(by: { $0.from < $1.from }) {
            if let last = result.last, span.from <= last.to {
                result[result.count - 1].to = max(last.to, span.to)
            } else {
                result.append(span)
            }
        }
        return result
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
