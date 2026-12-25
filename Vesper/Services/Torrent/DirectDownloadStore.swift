import Foundation

/// Everything needed to start or find again a direct Download. Kept apart from
/// `shared.json` so signed URLs and headers are never in a backup export, and
/// excluded from iCloud backup on disk.
public struct DirectDownloadSource: Codable, Sendable, Equatable {
    public var itemID: String
    public var url: URL
    public var headers: [String: String]
    public var displayName: String
    public var streamTitle: String?
    public var providerID: String?
    public var quality: String?
    public var expectedSizeBytes: Int64?
    /// Enough of the Stream to match it again after its signed link expires.
    public var remembered: RememberedStream?

    public init(
        itemID: String,
        url: URL,
        headers: [String: String],
        displayName: String,
        streamTitle: String? = nil,
        providerID: String? = nil,
        quality: String? = nil,
        expectedSizeBytes: Int64? = nil,
        remembered: RememberedStream? = nil
    ) {
        self.itemID = itemID
        self.url = url
        self.headers = headers
        self.displayName = displayName
        self.streamTitle = streamTitle
        self.providerID = providerID
        self.quality = quality
        self.expectedSizeBytes = expectedSizeBytes
        self.remembered = remembered
    }
}

public enum DirectDownloadSourcesLoadResult: Sendable, Equatable {
    case missing
    case loaded([String: DirectDownloadSource])
    case unreadable
}

/// Protected local storage for direct Download sources and resume data.
/// Resume data lives in its own files on disk, never in JSON state.
public struct DirectDownloadStore: Sendable {
    public static let fileProtection: FileProtectionType = .completeUntilFirstUserAuthentication
    public let downloadsDirectory: URL

    public init(downloadsDirectory: URL) {
        self.downloadsDirectory = downloadsDirectory
    }

    public var sourcesFileURL: URL {
        downloadsDirectory.appendingPathComponent(".direct-sources.json", isDirectory: false)
    }

    public var resumeDirectory: URL {
        downloadsDirectory.appendingPathComponent(".resume", isDirectory: true)
    }

    public func resumeFileURL(for itemID: String) -> URL {
        resumeDirectory.appendingPathComponent("\(sanitize(itemID)).resume", isDirectory: false)
    }

    public func loadSources() -> DirectDownloadSourcesLoadResult {
        guard FileManager.default.fileExists(atPath: sourcesFileURL.path) else {
            return .missing
        }
        guard let data = try? Data(contentsOf: sourcesFileURL), !data.isEmpty else {
            return .unreadable
        }
        do {
            let decoded = try JSONDecoder().decode([String: DirectDownloadSource].self, from: data)
            return .loaded(decoded)
        } catch {
            return .unreadable
        }
    }

    public func saveSources(_ sources: [String: DirectDownloadSource]) {
        guard !sources.isEmpty else {
            try? FileManager.default.removeItem(at: sourcesFileURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(sources) else { return }
        try? FileManager.default.createDirectory(
            at: downloadsDirectory,
            withIntermediateDirectories: true
        )
        writeProtected(data, to: sourcesFileURL)
    }

    public func writeResumeData(_ data: Data, for itemID: String) {
        try? FileManager.default.createDirectory(
            at: resumeDirectory,
            withIntermediateDirectories: true
        )
        excludeFromBackup(resumeDirectory)
        writeProtected(data, to: resumeFileURL(for: itemID))
    }

    public func resumeData(for itemID: String) -> Data? {
        try? Data(contentsOf: resumeFileURL(for: itemID))
    }

    public func removeResumeData(for itemID: String) {
        try? FileManager.default.removeItem(at: resumeFileURL(for: itemID))
    }

    public func removeEverything(for itemID: String, from sources: inout [String: DirectDownloadSource]) {
        sources.removeValue(forKey: itemID)
        saveSources(sources)
        removeResumeData(for: itemID)
    }

    // MARK: - Protection

    private func writeProtected(_ data: Data, to url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try data.write(
                to: url,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            // Simulators and some filesystems do not support every protection
            // class; still write the file without leaving the source in memory.
            try? data.write(to: url, options: .atomic)
        }
        try? FileManager.default.setAttributes(
            [.protectionKey: Self.fileProtection],
            ofItemAtPath: url.path
        )
        excludeFromBackup(url)
    }

    private func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    private func sanitize(_ raw: String) -> String {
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
        if result.isEmpty || result == "." || result == ".." {
            result = "download"
        }
        return String(result.prefix(120))
    }
}
