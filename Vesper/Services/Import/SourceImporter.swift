import Foundation

// MARK: - Models

public enum ImportSourceKind: String, Sendable, Equatable {
    case stremioAddon
    case pluginRepository

    public var displayName: String {
        switch self {
        case .stremioAddon: return "Stremio Addon"
        case .pluginRepository: return "Plugin Repository"
        }
    }
}

public enum ImportItemOutcome: String, Sendable, Equatable {
    case installed
    case alreadyPresent
    case failed
}

public struct ImportItemResult: Identifiable, Sendable, Equatable {
    public let id: String
    public let label: String
    public let urlString: String?
    public let kind: ImportSourceKind
    public let outcome: ImportItemOutcome
    public let message: String?

    public init(
        id: String,
        label: String,
        urlString: String?,
        kind: ImportSourceKind,
        outcome: ImportItemOutcome,
        message: String? = nil
    ) {
        self.id = id
        self.label = label
        self.urlString = urlString
        self.kind = kind
        self.outcome = outcome
        self.message = message
    }

    public static func failed(
        label: String,
        urlString: String?,
        kind: ImportSourceKind,
        message: String
    ) -> ImportItemResult {
        ImportItemResult(
            id: "failed:\(urlString ?? label):\(UUID().uuidString)",
            label: label,
            urlString: urlString,
            kind: kind,
            outcome: .failed,
            message: message
        )
    }
}

public struct SourceImportResult: Sendable, Equatable {
    public var items: [ImportItemResult]
    public var tmdbAPIKeyApplied: Bool

    public init(items: [ImportItemResult] = [], tmdbAPIKeyApplied: Bool = false) {
        self.items = items
        self.tmdbAPIKeyApplied = tmdbAPIKeyApplied
    }

    public var installedCount: Int { items.filter { $0.outcome == .installed }.count }
    public var alreadyPresentCount: Int { items.filter { $0.outcome == .alreadyPresent }.count }
    public var failedCount: Int { items.filter { $0.outcome == .failed }.count }
    public var isEmpty: Bool { items.isEmpty && !tmdbAPIKeyApplied }
}

public struct NuvioBackupExtraction: Sendable, Equatable {
    public var addonURLs: [String]
    public var pluginRepositoryURLs: [String]
    public var tmdbAPIKey: String?

    public init(
        addonURLs: [String] = [],
        pluginRepositoryURLs: [String] = [],
        tmdbAPIKey: String? = nil
    ) {
        self.addonURLs = addonURLs
        self.pluginRepositoryURLs = pluginRepositoryURLs
        self.tmdbAPIKey = tmdbAPIKey
    }
}

public enum SourceImporterError: Error, LocalizedError, Equatable {
    case invalidJSON
    case invalidURL
    case invalidStremioCredentials
    case httpStatus(Int)
    case invalidResponse
    case stremioError(String)
    case unrecognizedSource

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "The pasted text or file is not valid JSON."
        case .invalidURL:
            return "Enter a valid http or https URL."
        case .invalidStremioCredentials:
            return "Enter your Stremio email and password."
        case .httpStatus(let status):
            return "The server returned HTTP status \(status)."
        case .invalidResponse:
            return "The server returned an unexpected response."
        case .stremioError(let message):
            return "Stremio: \(message)"
        case .unrecognizedSource:
            return "URL did not return a recognized Stremio Addon manifest or Nuvio Plugin Repository."
        }
    }
}

// MARK: - SourceImporter

/// Imports Stremio Addons and Nuvio Plugin Repositories from Nuvio/JSON
/// backups, a Stremio account, or pasted URL lists. Credentials and auth
/// tokens are used only for the active request and are never persisted or
/// logged.
public struct SourceImporter: Sendable {
    public static let stremioLoginURL = URL(string: "https://api.strem.io/api/login")!
    public static let stremioAddonCollectionURL = URL(string: "https://api.strem.io/api/addonCollectionGet")!

    public let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Nuvio / JSON backup extraction

    public static func extractNuvioBackup(data: Data) throws -> NuvioBackupExtraction {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SourceImporterError.invalidJSON
        }
        return extractNuvioBackup(object: root)
    }

    public static func extractNuvioBackup(jsonString: String) throws -> NuvioBackupExtraction {
        guard let data = jsonString.data(using: .utf8) else {
            throw SourceImporterError.invalidJSON
        }
        return try extractNuvioBackup(data: data)
    }

    public static func extractNuvioBackup(object: Any) -> NuvioBackupExtraction {
        var accumulator = BackupAccumulator()
        accumulator.walk(object, context: .generic)
        return NuvioBackupExtraction(
            addonURLs: accumulator.addonURLs,
            pluginRepositoryURLs: accumulator.repositoryURLs,
            tmdbAPIKey: accumulator.tmdbAPIKey
        )
    }

    // MARK: - Bulk paste parsing

    public static func parseBulkURLs(_ text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ","))
        var seen = Set<String>()
        var urls: [String] = []
        for raw in text.components(separatedBy: separators) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalizedString: String
            let key: String
            if let normalized = AddonURLNormalizer.normalize(trimmed) {
                normalizedString = normalized.absoluteString
                key = normalizedString
            } else {
                normalizedString = trimmed
                key = "invalid:\(trimmed.lowercased())"
            }
            if seen.insert(key).inserted {
                urls.append(normalizedString)
            }
        }
        return urls
    }

    // MARK: - Stremio account

    /// Logs into the Stremio API, fetches the account's Addon collection, and
    /// returns normalized Addon manifest URLs. The auth key and password stay
    /// local to this call and are discarded immediately.
    public func fetchStremioAddonURLs(email: String, password: String) async throws -> [String] {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            throw SourceImporterError.invalidStremioCredentials
        }

        let loginResponse = try await postJSON(
            url: Self.stremioLoginURL,
            body: [
                "email": trimmedEmail,
                "password": password
            ]
        )
        try Self.throwIfStremioError(in: loginResponse)
        guard let loginResult = loginResponse["result"] as? [String: Any],
              let authKey = Self.nonEmptyString(loginResult["authKey"]) else {
            throw SourceImporterError.invalidResponse
        }

        let collectionResponse = try await postJSON(
            url: Self.stremioAddonCollectionURL,
            body: [
                "authKey": authKey,
                "update": true
            ]
        )
        try Self.throwIfStremioError(in: collectionResponse)
        return try Self.extractStremioAddonURLs(fromCollectionResponse: collectionResponse)
    }

    public static func extractStremioAddonURLs(
        fromCollectionResponse response: [String: Any]
    ) throws -> [String] {
        try throwIfStremioError(in: response)

        var containers: [Any] = []
        if let result = response["result"], !(result is NSNull) {
            containers.append(result)
        } else if let addons = response["addons"] {
            containers.append(["addons": addons])
        } else {
            throw SourceImporterError.invalidResponse
        }

        var addonValues: [Any] = []
        for container in containers {
            if let array = container as? [Any] {
                addonValues.append(contentsOf: array)
            } else if let dictionary = container as? [String: Any] {
                if let addons = dictionary["addons"] as? [Any] {
                    addonValues.append(contentsOf: addons)
                } else if let collection = dictionary["addonCollection"] {
                    if let array = collection as? [Any] {
                        addonValues.append(contentsOf: array)
                    } else if let collectionDictionary = collection as? [String: Any],
                              let addons = collectionDictionary["addons"] as? [Any] {
                        addonValues.append(contentsOf: addons)
                    }
                }
            }
        }

        var seen = Set<String>()
        var urls: [String] = []
        for value in addonValues {
            var candidates: [String] = []
            if let string = value as? String {
                candidates.append(string)
            } else if let dictionary = value as? [String: Any] {
                let preferredKeys = ["transportUrl", "manifestUrl", "addonUrl", "url"]
                for key in preferredKeys {
                    if let string = dictionary.first(where: {
                        normalizedKey($0.key) == normalizedKey(key)
                    })?.value as? String {
                        candidates.append(string)
                        break
                    }
                }
                if candidates.isEmpty,
                   let manifest = dictionary["manifest"] as? [String: Any],
                   let string = nonEmptyString(manifest["transportUrl"]) ?? nonEmptyString(manifest["url"]) {
                    candidates.append(string)
                }
            }

            for candidate in candidates {
                guard let normalized = AddonURLNormalizer.manifestURL(from: candidate)?.absoluteString else {
                    continue
                }
                if seen.insert(normalized).inserted {
                    urls.append(normalized)
                }
            }
        }
        return urls
    }

    // MARK: - Bulk source detection

    public func detectSourceKind(at url: URL) async throws -> ImportSourceKind {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AddonURLNormalizer.browserUserAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceImporterError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw SourceImporterError.httpStatus(http.statusCode)
        }

        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SourceImporterError.invalidJSON
        }

        if let dictionary = root as? [String: Any] {
            if dictionary["providers"] is [Any]
                || dictionary["plugins"] is [Any]
                || dictionary["scrapers"] is [Any] {
                return .pluginRepository
            }
            if Self.nonEmptyString(dictionary["id"]) != nil,
               dictionary["resources"] != nil
                || dictionary["types"] != nil
                || dictionary["catalogs"] != nil {
                return .stremioAddon
            }
        } else if root is [Any] {
            return .pluginRepository
        }
        throw SourceImporterError.unrecognizedSource
    }

    // MARK: - Import entry points

    @MainActor
    func importNuvioBackup(
        data: Data,
        importTMDBKey: Bool,
        into container: AppContainer
    ) async throws -> SourceImportResult {
        let extraction = try Self.extractNuvioBackup(data: data)
        return await importExtraction(
            extraction,
            importTMDBKey: importTMDBKey,
            into: container
        )
    }

    @MainActor
    func importStremioAccount(
        email: String,
        password: String,
        into container: AppContainer
    ) async throws -> SourceImportResult {
        let urls = try await fetchStremioAddonURLs(email: email, password: password)
        let items = await installAddons(urls, into: container)
        return SourceImportResult(items: items, tmdbAPIKeyApplied: false)
    }

    @MainActor
    func importBulkPaste(
        _ text: String,
        into container: AppContainer
    ) async -> SourceImportResult {
        let urls = Self.parseBulkURLs(text)
        guard !urls.isEmpty else {
            return SourceImportResult(items: [], tmdbAPIKeyApplied: false)
        }

        let indexed = await withTaskGroup(of: (Int, ImportItemResult).self) { group in
            for (index, rawURL) in urls.enumerated() {
                group.addTask {
                    let result = await self.importBulkItem(rawURL, into: container)
                    return (index, result)
                }
            }
            var collected: [(Int, ImportItemResult)] = []
            for await pair in group {
                collected.append(pair)
            }
            return collected
        }
        let items = indexed.sorted { $0.0 < $1.0 }.map(\.1)
        return SourceImportResult(items: items, tmdbAPIKeyApplied: false)
    }

    // MARK: - Shared import execution

    @MainActor
    private func importExtraction(
        _ extraction: NuvioBackupExtraction,
        importTMDBKey: Bool,
        into container: AppContainer
    ) async -> SourceImportResult {
        async let addonItems = installAddons(extraction.addonURLs, into: container)
        async let repositoryItems = installRepositories(
            extraction.pluginRepositoryURLs,
            into: container
        )
        let (installedAddons, installedRepositories) = await (addonItems, repositoryItems)

        var tmdbKeyApplied = false
        if importTMDBKey,
           let key = extraction.tmdbAPIKey?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            do {
                try await container.updateSettings { $0.tmdbAPIKey = key }
                tmdbKeyApplied = true
            } catch {
                tmdbKeyApplied = false
            }
        }

        return SourceImportResult(
            items: installedAddons + installedRepositories,
            tmdbAPIKeyApplied: tmdbKeyApplied
        )
    }

    @MainActor
    private func installAddons(
        _ rawURLs: [String],
        into container: AppContainer
    ) async -> [ImportItemResult] {
        guard !rawURLs.isEmpty else { return [] }
        let indexed = await withTaskGroup(of: (Int, ImportItemResult).self) { group in
            for (index, rawURL) in rawURLs.enumerated() {
                group.addTask {
                    let result = await self.installAddonItem(rawURL, into: container)
                    return (index, result)
                }
            }
            var collected: [(Int, ImportItemResult)] = []
            for await pair in group {
                collected.append(pair)
            }
            return collected
        }
        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
    }

    @MainActor
    private func installRepositories(
        _ rawURLs: [String],
        into container: AppContainer
    ) async -> [ImportItemResult] {
        guard !rawURLs.isEmpty else { return [] }
        let indexed = await withTaskGroup(of: (Int, ImportItemResult).self) { group in
            for (index, rawURL) in rawURLs.enumerated() {
                group.addTask {
                    let result = await self.installRepositoryItem(rawURL, into: container)
                    return (index, result)
                }
            }
            var collected: [(Int, ImportItemResult)] = []
            for await pair in group {
                collected.append(pair)
            }
            return collected
        }
        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
    }

    @MainActor
    private func importBulkItem(
        _ rawURL: String,
        into container: AppContainer
    ) async -> ImportItemResult {
        guard let url = AddonURLNormalizer.normalize(rawURL) else {
            return .failed(
                label: rawURL,
                urlString: rawURL,
                kind: .stremioAddon,
                message: SourceImporterError.invalidURL.localizedDescription
            )
        }

        let kind: ImportSourceKind
        do {
            kind = try await detectSourceKind(at: url)
        } catch {
            return .failed(
                label: url.host ?? url.absoluteString,
                urlString: url.absoluteString,
                kind: .stremioAddon,
                message: error.localizedDescription
            )
        }

        switch kind {
        case .stremioAddon:
            return await installAddonItem(url.absoluteString, into: container)
        case .pluginRepository:
            return await installRepositoryItem(url.absoluteString, into: container)
        }
    }

    @MainActor
    private func installAddonItem(
        _ rawURL: String,
        into container: AppContainer
    ) async -> ImportItemResult {
        guard let normalized = AddonURLNormalizer.manifestURL(from: rawURL) else {
            return .failed(
                label: rawURL,
                urlString: rawURL,
                kind: .stremioAddon,
                message: SourceImporterError.invalidURL.localizedDescription
            )
        }
        let key = normalized.absoluteString

        if let existing = container.profileManager.addons.first(where: { addon in
            Self.normalizedExistingManifest(addon.manifestURL) == key
        }) {
            return ImportItemResult(
                id: "addon:\(key)",
                label: existing.name,
                urlString: key,
                kind: .stremioAddon,
                outcome: .alreadyPresent
            )
        }

        do {
            let addon = try await container.installAddon(from: key)
            return ImportItemResult(
                id: "addon:\(key)",
                label: addon.name,
                urlString: key,
                kind: .stremioAddon,
                outcome: .installed
            )
        } catch {
            return ImportItemResult(
                id: "addon:\(key)",
                label: normalized.host ?? key,
                urlString: key,
                kind: .stremioAddon,
                outcome: .failed,
                message: error.localizedDescription
            )
        }
    }

    @MainActor
    private func installRepositoryItem(
        _ rawURL: String,
        into container: AppContainer
    ) async -> ImportItemResult {
        guard let normalized = AddonURLNormalizer.normalize(rawURL) else {
            return .failed(
                label: rawURL,
                urlString: rawURL,
                kind: .pluginRepository,
                message: SourceImporterError.invalidURL.localizedDescription
            )
        }
        let key = normalized.absoluteString

        if let existing = container.profileManager.pluginRepositories.first(where: { repository in
            Self.normalizedExistingRepository(repository.manifestURL) == key
        }) {
            return ImportItemResult(
                id: "repo:\(key)",
                label: existing.name,
                urlString: key,
                kind: .pluginRepository,
                outcome: .alreadyPresent
            )
        }

        do {
            let repository = try await container.addPluginRepository(from: key)
            let pluginCount = container.profileManager.plugins
                .filter { $0.repositoryID == repository.id }
                .count
            let message = "\(pluginCount) \(pluginCount == 1 ? "Plugin" : "Plugins")"
            return ImportItemResult(
                id: "repo:\(key)",
                label: repository.name,
                urlString: key,
                kind: .pluginRepository,
                outcome: .installed,
                message: message
            )
        } catch {
            return ImportItemResult(
                id: "repo:\(key)",
                label: normalized.host ?? key,
                urlString: key,
                kind: .pluginRepository,
                outcome: .failed,
                message: error.localizedDescription
            )
        }
    }

    private static func normalizedExistingManifest(_ url: URL) -> String {
        let normalized = AddonURLNormalizer.normalize(url.absoluteString) ?? url
        return AddonURLNormalizer.normalizedManifestURL(normalized).absoluteString
    }

    private static func normalizedExistingRepository(_ url: URL) -> String {
        (AddonURLNormalizer.normalize(url.absoluteString) ?? url).absoluteString
    }

    // MARK: - Networking helpers

    private func postJSON(url: URL, body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AddonURLNormalizer.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceImporterError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw SourceImporterError.httpStatus(http.statusCode)
        }
        guard let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SourceImporterError.invalidResponse
        }
        return dictionary
    }

    private static func throwIfStremioError(in response: [String: Any]) throws {
        if let error = response["error"], !(error is NSNull) {
            throw SourceImporterError.stremioError(errorMessage(from: error))
        }
        if let result = response["result"] as? [String: Any],
           let error = result["error"], !(error is NSNull) {
            throw SourceImporterError.stremioError(errorMessage(from: error))
        }
    }

    private static func errorMessage(from error: Any) -> String {
        if let string = error as? String, !string.isEmpty {
            return string
        }
        if let dictionary = error as? [String: Any] {
            if let message = nonEmptyString(dictionary["message"]) {
                return message
            }
            if let code = dictionary["code"] {
                return "Request failed (code \(code))."
            }
        }
        return "Request failed."
    }

    // MARK: - JSON helpers

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedKey(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

// MARK: - Backup extraction accumulator

private enum URLClassifier {
    static func isURLString(_ raw: String) -> Bool {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered.isEmpty { return false }
        if lowered.hasPrefix("stremio://") || lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
            return true
        }
        return false
    }
}

private struct BackupAccumulator {
    enum Context {
        case generic
        case addon
        case repository
    }

    var addonURLs: [String] = []
    var repositoryURLs: [String] = []
    var tmdbAPIKey: String?
    private var addonSet = Set<String>()
    private var repositorySet = Set<String>()

    mutating func walk(_ value: Any, context: Context) {
        if let dictionary = value as? [String: Any] {
            for key in dictionary.keys.sorted() {
                guard let child = dictionary[key] else { continue }
                let normalized = Self.normalizedKey(key)

                if normalized == "tmdbapikey" || normalized == "tmdbkey" {
                    if let string = Self.nonEmptyString(child) {
                        tmdbAPIKey = string
                    }
                    continue
                }

                switch normalized {
                case "addons", "stremioaddons":
                    walk(child, context: .addon)
                case "repositories", "pluginrepositories":
                    walk(child, context: .repository)
                case "manifesturl", "transporturl", "addonurl":
                    if context == .repository {
                        walkRepositoryValue(child)
                    } else {
                        walkAddonValue(child)
                    }
                case "repourl", "providersurl", "repositoryurl", "providerurl":
                    walkRepositoryValue(child)
                case "url":
                    if context == .addon {
                        walkAddonValue(child)
                    } else if context == .repository {
                        walkRepositoryValue(child)
                    } else {
                        classify(child as? String ?? "", context: .generic)
                    }
                default:
                    walk(child, context: context)
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                if let string = item as? String {
                    switch context {
                    case .addon:
                        classify(string, context: .addon)
                    case .repository:
                        if URLClassifier.isURLString(string) {
                            addRepository(string)
                        }
                    case .generic:
                        classify(string, context: .generic)
                    }
                } else {
                    walk(item, context: context)
                }
            }
        } else if let string = value as? String {
            classify(string, context: context)
        }
    }

    private mutating func walkAddonValue(_ value: Any) {
        if let string = value as? String {
            addAddon(string)
        } else {
            walk(value, context: .addon)
        }
    }

    private mutating func walkRepositoryValue(_ value: Any) {
        if let string = value as? String {
            addRepository(string)
        } else {
            walk(value, context: .repository)
        }
    }

    private mutating func classify(_ raw: String, context: Context) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard URLClassifier.isURLString(trimmed) else { return }
        let lowered = trimmed.lowercased()
        let isStremio = lowered.hasPrefix("stremio://")

        switch context {
        case .addon:
            if isStremio || lowered.contains("manifest.json") {
                addAddon(trimmed)
            }
        case .repository:
            if lowered.contains(".json") || isStremio {
                addRepository(trimmed)
            }
        case .generic:
            if lowered.contains("providers.json")
                || lowered.contains("plugins.json")
                || lowered.contains("scrapers.json")
                || lowered.contains("plugin-manifest")
                || lowered.contains("pluginmanifest") {
                addRepository(trimmed)
            } else if lowered.contains("manifest.json") || isStremio {
                addAddon(trimmed)
            } else if lowered.contains("repo") && lowered.contains(".json") {
                addRepository(trimmed)
            } else if lowered.contains("plugin") && lowered.contains(".json") {
                addRepository(trimmed)
            }
        }
    }

    private mutating func addAddon(_ raw: String) {
        guard let normalized = AddonURLNormalizer.manifestURL(from: raw)?.absoluteString else {
            return
        }
        if addonSet.insert(normalized).inserted {
            addonURLs.append(normalized)
        }
    }

    private mutating func addRepository(_ raw: String) {
        guard let normalized = AddonURLNormalizer.normalize(raw)?.absoluteString else {
            return
        }
        if repositorySet.insert(normalized).inserted {
            repositoryURLs.append(normalized)
        }
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedKey(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
