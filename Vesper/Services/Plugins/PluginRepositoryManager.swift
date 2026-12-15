import Foundation

public enum PluginRepositoryError: Error, LocalizedError, Equatable {
    case httpStatus(Int)
    case invalidManifest
    case invalidScriptURL
    case scriptDownloadFailed
    case cacheDirectoryUnavailable

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            return "Plugin Repository request failed with HTTP status \(status)."
        case .invalidManifest:
            return "Plugin Repository manifest could not be parsed."
        case .invalidScriptURL:
            return "Plugin script URL is invalid."
        case .scriptDownloadFailed:
            return "Plugin script could not be downloaded."
        case .cacheDirectoryUnavailable:
            return "Plugin script cache directory is unavailable."
        }
    }
}

public struct PluginRepositoryEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var author: String?
    public var description: String?
    public var scriptURL: URL
    public var iconURL: URL?

    public init(
        id: String,
        name: String,
        version: String = "1.0.0",
        author: String? = nil,
        description: String? = nil,
        scriptURL: URL,
        iconURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.description = description
        self.scriptURL = scriptURL
        self.iconURL = iconURL
    }
}

public struct PluginRepositoryManifest: Codable, Sendable, Hashable {
    public var name: String?
    public var plugins: [PluginRepositoryEntry]

    public init(name: String? = nil, plugins: [PluginRepositoryEntry]) {
        self.name = name
        self.plugins = plugins
    }
}

/// Fetches Nuvio Plugin Repository manifests, caches Plugin JS scripts under
/// Application Support/Plugins, and syncs shared Plugin records into
/// ProfileManager.
public struct PluginRepositoryManager: Sendable {
    public let session: URLSession
    public let cacheDirectory: URL

    public init(session: URLSession = .shared, cacheDirectory: URL? = nil) {
        self.session = session
        self.cacheDirectory = cacheDirectory
            ?? LocalStore.defaultBaseDirectory().appendingPathComponent("Plugins", isDirectory: true)
    }

    public func fetchRepositoryManifest(from manifestURL: URL) async throws -> PluginRepositoryManifest {
        var request = URLRequest(url: manifestURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw PluginRepositoryError.invalidManifest
        }
        guard (200...299).contains(http.statusCode) else {
            throw PluginRepositoryError.httpStatus(http.statusCode)
        }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw PluginRepositoryError.invalidManifest
        }

        let manifestName: String?
        let rawEntries: [[String: Any]]
        if let array = root as? [[String: Any]] {
            manifestName = nil
            rawEntries = array
        } else if let dictionary = root as? [String: Any] {
            manifestName = Self.nonEmptyString(dictionary["name"])
            if let providers = dictionary["providers"] as? [[String: Any]] {
                rawEntries = providers
            } else if let plugins = dictionary["plugins"] as? [[String: Any]] {
                rawEntries = plugins
            } else if let scrapers = dictionary["scrapers"] as? [[String: Any]] {
                rawEntries = scrapers
            } else {
                rawEntries = []
            }
        } else {
            throw PluginRepositoryError.invalidManifest
        }

        let baseURL = manifestURL.deletingLastPathComponent()
        let entries = rawEntries.enumerated().compactMap { index, raw -> PluginRepositoryEntry? in
            Self.entry(from: raw, index: index, baseURL: baseURL)
        }
        return PluginRepositoryManifest(name: manifestName, plugins: entries)
    }

    @MainActor
    public func syncRepository(
        _ repository: PluginRepository,
        into profileManager: ProfileManager
    ) async throws -> [Plugin] {
        if !profileManager.isBootstrapped {
            try await profileManager.bootstrap()
        }
        let manifest = try await fetchRepositoryManifest(from: repository.manifestURL)
        let existingByID = Dictionary(
            profileManager.plugins
                .filter { $0.repositoryID == repository.id }
                .map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var synced: [Plugin] = []
        let now = Date()
        for entry in manifest.plugins {
            let scriptData = try await downloadScript(from: entry.scriptURL)
            try saveScript(scriptData, for: entry.id)

            let existing = existingByID[entry.id]
            let plugin = Plugin(
                id: entry.id,
                repositoryID: repository.id,
                name: entry.name,
                version: entry.version,
                author: entry.author,
                description: entry.description,
                scriptURL: entry.scriptURL,
                iconURL: entry.iconURL,
                isEnabled: existing?.isEnabled ?? true,
                installedAt: existing?.installedAt ?? now,
                updatedAt: now
            )
            try await profileManager.upsertPlugin(plugin)
            synced.append(plugin)
        }

        let syncedIDs = Set(synced.map(\.id))
        for stale in existingByID.values where !syncedIDs.contains(stale.id) {
            try? await profileManager.removePlugin(id: stale.id)
            try? FileManager.default.removeItem(at: cachedScriptURL(for: stale.id))
        }

        var updatedRepository = repository
        if let name = manifest.name, !name.isEmpty {
            updatedRepository.name = name
        }
        updatedRepository.lastRefreshedAt = now
        try await profileManager.upsertPluginRepository(updatedRepository)

        return synced
    }

    // MARK: - Script cache

    public func cachedScriptURL(for pluginID: String) -> URL {
        let sanitized = Self.sanitizedID(pluginID)
        return cacheDirectory.appendingPathComponent("\(sanitized).js", isDirectory: false)
    }

    public func saveScript(_ data: Data, for pluginID: String) throws {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        } catch {
            throw PluginRepositoryError.cacheDirectoryUnavailable
        }
        try data.write(to: cachedScriptURL(for: pluginID), options: .atomic)
    }

    public func loadCachedScript(for pluginID: String) throws -> String {
        let data = try Data(contentsOf: cachedScriptURL(for: pluginID))
        return String(decoding: data, as: UTF8.self)
    }

    public func downloadScript(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/javascript, text/javascript, */*", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw PluginRepositoryError.scriptDownloadFailed
        }
        guard (200...299).contains(http.statusCode) else {
            throw PluginRepositoryError.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: - Parsing

    private static func entry(
        from raw: [String: Any],
        index: Int,
        baseURL: URL
    ) -> PluginRepositoryEntry? {
        let rawName = nonEmptyString(raw["name"])
            ?? nonEmptyString(raw["title"])
            ?? nonEmptyString(raw["id"])
            ?? "Plugin \(index + 1)"
        let id = nonEmptyString(raw["id"]) ?? slug(rawName) ?? "plugin-\(index + 1)"

        let scriptString = nonEmptyString(raw["scriptUrl"])
            ?? nonEmptyString(raw["scriptURL"])
            ?? nonEmptyString(raw["url"])
            ?? nonEmptyString(raw["jsUrl"])
            ?? nonEmptyString(raw["jsurl"])
            ?? nonEmptyString(raw["downloadUrl"])
            ?? nonEmptyString(raw["source"])
        guard let scriptString,
              let scriptURL = resolveURL(scriptString, relativeTo: baseURL) else {
            return nil
        }

        let iconString = nonEmptyString(raw["icon"])
            ?? nonEmptyString(raw["iconUrl"])
            ?? nonEmptyString(raw["iconURL"])
            ?? nonEmptyString(raw["logo"])
        let iconURL = iconString.flatMap { resolveURL($0, relativeTo: baseURL) }

        let author: String?
        if let authorString = raw["author"] as? String {
            author = nonEmptyString(authorString)
        } else if let authorDict = raw["author"] as? [String: Any] {
            author = nonEmptyString(authorDict["name"])
        } else {
            author = nil
        }

        let version = nonEmptyString(raw["version"])
            ?? (raw["version"].flatMap { "\($0)" })
            ?? "1.0.0"
        let description = nonEmptyString(raw["description"])
            ?? nonEmptyString(raw["desc"])

        return PluginRepositoryEntry(
            id: id,
            name: rawName,
            version: version,
            author: author,
            description: description,
            scriptURL: scriptURL,
            iconURL: iconURL
        )
    }

    private static func resolveURL(_ string: String, relativeTo baseURL: URL) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            return absolute
        }
        return URL(string: trimmed, relativeTo: baseURL)?.absoluteURL
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func slug(_ value: String) -> String? {
        let lowered = value.lowercased()
        var result = ""
        var lastWasDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func sanitizedID(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        var result = ""
        for scalar in id.unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("_")
            }
        }
        if result.isEmpty || result == "." || result == ".." {
            result = "plugin"
        }
        return result
    }
}
