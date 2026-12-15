import Foundation

/// A catalog entry declared by a Stremio-protocol Addon manifest.
public struct AddonCatalog: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var type: String
    public var name: String?

    public init(id: String, type: String, name: String? = nil) {
        self.id = id
        self.type = type
        self.name = name
    }
}

/// A remote Stremio-protocol service installed by manifest URL that supplies
/// catalogs, metadata, streams, or subtitles.
public struct Addon: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var manifestURL: URL
    public var version: String
    public var description: String?
    public var resources: [String]
    public var types: [String]
    public var catalogs: [AddonCatalog]
    public var isEnabled: Bool
    public var installedAt: Date
    public var updatedAt: Date?

    public init(
        id: String,
        name: String,
        manifestURL: URL,
        version: String = "1.0.0",
        description: String? = nil,
        resources: [String] = [],
        types: [String] = [],
        catalogs: [AddonCatalog] = [],
        isEnabled: Bool = true,
        installedAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.manifestURL = manifestURL
        self.version = version
        self.description = description
        self.resources = resources
        self.types = types
        self.catalogs = catalogs
        self.isEnabled = isEnabled
        self.installedAt = installedAt
        self.updatedAt = updatedAt
    }
}
