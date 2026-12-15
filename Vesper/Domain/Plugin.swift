import Foundation

/// A remote manifest URL listing installable Nuvio Plugins, their metadata,
/// and update versions.
public struct PluginRepository: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var manifestURL: URL
    public var isEnabled: Bool
    public var addedAt: Date
    public var lastRefreshedAt: Date?

    public init(
        id: String? = nil,
        name: String,
        manifestURL: URL,
        isEnabled: Bool = true,
        addedAt: Date = Date(),
        lastRefreshedAt: Date? = nil
    ) {
        self.id = id ?? manifestURL.absoluteString
        self.name = name
        self.manifestURL = manifestURL
        self.isEnabled = isEnabled
        self.addedAt = addedAt
        self.lastRefreshedAt = lastRefreshedAt
    }
}

/// A local JavaScript scraper fetched from a Plugin Repository and executed
/// on-device to discover streams for a Title or Episode.
public struct Plugin: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var repositoryID: String?
    public var name: String
    public var version: String
    public var author: String?
    public var description: String?
    public var scriptURL: URL
    public var iconURL: URL?
    public var isEnabled: Bool
    public var installedAt: Date
    public var updatedAt: Date?

    public init(
        id: String,
        repositoryID: String? = nil,
        name: String,
        version: String = "1.0.0",
        author: String? = nil,
        description: String? = nil,
        scriptURL: URL,
        iconURL: URL? = nil,
        isEnabled: Bool = true,
        installedAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.repositoryID = repositoryID
        self.name = name
        self.version = version
        self.author = author
        self.description = description
        self.scriptURL = scriptURL
        self.iconURL = iconURL
        self.isEnabled = isEnabled
        self.installedAt = installedAt
        self.updatedAt = updatedAt
    }
}
