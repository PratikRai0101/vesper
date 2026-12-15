import XCTest
@testable import Vesper

final class PluginRepositoryManagerTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    override func tearDown() {
        MockURLProtocol.reset()
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    private func makeTemporaryDirectory(_ label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VesperPluginRepo-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        return directory
    }

    @MainActor
    private func makeManager(cacheDirectory: URL) async throws -> ProfileManager {
        let root = try makeTemporaryDirectory("store")
        let store = LocalStore(baseDirectory: root)
        let manager = ProfileManager(store: store)
        try await manager.bootstrap()
        return manager
    }

    @MainActor
    func testFetchTopLevelArrayManifestResolvesRelativeURLsAndCachesScripts() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url.path {
            case "/nuvio/manifest.json":
                return .json("""
                [
                  {
                    "id": "plugin.alpha",
                    "name": "Alpha Scraper",
                    "version": "1.2.0",
                    "author": {"name": "Alice"},
                    "description": "Alpha desc",
                    "url": "scripts/alpha.js",
                    "icon": "icons/alpha.png"
                  },
                  {
                    "name": "Beta Scraper",
                    "url": "https://cdn.example.com/beta.js"
                  }
                ]
                """)
            case "/nuvio/scripts/alpha.js":
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/javascript"],
                    body: Data("console.log('alpha');".utf8)
                )
            case "/beta.js":
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/javascript"],
                    body: Data("module.exports = {};".utf8)
                )
            default:
                return .json("{}", status: 404)
            }
        }

        let cacheDirectory = try makeTemporaryDirectory("cache").appendingPathComponent("Plugins", isDirectory: true)
        let repositoryManager = PluginRepositoryManager(
            session: MockURLProtocol.makeSession(),
            cacheDirectory: cacheDirectory
        )
        let manifestURL = URL(string: "https://repos.example.com/nuvio/manifest.json")!
        let repository = PluginRepository(name: "Original Name", manifestURL: manifestURL)
        let profileManager = try await makeManager(cacheDirectory: cacheDirectory)

        let plugins = try await repositoryManager.syncRepository(repository, into: profileManager)
        XCTAssertEqual(plugins.count, 2)

        let alpha = try XCTUnwrap(plugins.first(where: { $0.id == "plugin.alpha" }))
        XCTAssertEqual(alpha.name, "Alpha Scraper")
        XCTAssertEqual(alpha.version, "1.2.0")
        XCTAssertEqual(alpha.author, "Alice")
        XCTAssertEqual(alpha.description, "Alpha desc")
        XCTAssertEqual(alpha.scriptURL.absoluteString, "https://repos.example.com/nuvio/scripts/alpha.js")
        XCTAssertEqual(alpha.iconURL?.absoluteString, "https://repos.example.com/nuvio/icons/alpha.png")
        XCTAssertEqual(alpha.repositoryID, repository.id)
        XCTAssertTrue(alpha.isEnabled)

        let beta = try XCTUnwrap(plugins.first(where: { $0.name == "Beta Scraper" }))
        XCTAssertEqual(beta.id, "beta-scraper")
        XCTAssertEqual(beta.scriptURL.absoluteString, "https://cdn.example.com/beta.js")

        // Scripts are cached under Plugins/<sanitizedId>.js.
        let alphaFile = cacheDirectory.appendingPathComponent("plugin.alpha.js")
        let betaFile = cacheDirectory.appendingPathComponent("beta-scraper.js")
        XCTAssertTrue(FileManager.default.fileExists(atPath: alphaFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: betaFile.path))
        XCTAssertEqual(
            try repositoryManager.loadCachedScript(for: "plugin.alpha"),
            "console.log('alpha');"
        )
        XCTAssertEqual(
            try repositoryManager.loadCachedScript(for: "beta-scraper"),
            "module.exports = {};"
        )

        // ProfileManager shared state is synced.
        XCTAssertEqual(Set(profileManager.plugins.map(\.id)), ["plugin.alpha", "beta-scraper"])
        let storedRepository = try XCTUnwrap(profileManager.pluginRepositories.first)
        XCTAssertEqual(storedRepository.manifestURL, manifestURL)
        XCTAssertEqual(storedRepository.name, "Original Name")
        XCTAssertNotNil(storedRepository.lastRefreshedAt)
    }

    @MainActor
    func testDictionaryManifestWithProvidersPreservesEnabledStateAndRemovesStalePlugins() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url.path {
            case "/community/manifest.json":
                return .json("""
                {
                  "name": "Community Repo",
                  "providers": [
                    {
                      "id": "plugin.alpha",
                      "name": "Alpha v2",
                      "version": "2.0.0",
                      "author": "Bob",
                      "scriptUrl": "alpha.js"
                    }
                  ]
                }
                """)
            case "/community/alpha.js":
                return MockURLProtocol.Stub(
                    statusCode: 200,
                    headers: ["Content-Type": "application/javascript"],
                    body: Data("exports.getStreams = function() { return []; };".utf8)
                )
            default:
                return .json("{}", status: 404)
            }
        }

        let cacheDirectory = try makeTemporaryDirectory("cache-dict").appendingPathComponent("Plugins", isDirectory: true)
        let repositoryManager = PluginRepositoryManager(
            session: MockURLProtocol.makeSession(),
            cacheDirectory: cacheDirectory
        )
        let profileManager = try await makeManager(cacheDirectory: cacheDirectory)
        let manifestURL = URL(string: "https://repos.example.com/community/manifest.json")!
        let repository = PluginRepository(name: "Old Name", manifestURL: manifestURL)
        try await profileManager.upsertPluginRepository(repository)

        let installedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let existing = Plugin(
            id: "plugin.alpha",
            repositoryID: repository.id,
            name: "Alpha",
            version: "1.0.0",
            scriptURL: URL(string: "https://repos.example.com/community/old.js")!,
            isEnabled: false,
            installedAt: installedAt
        )
        let stale = Plugin(
            id: "plugin.stale",
            repositoryID: repository.id,
            name: "Stale",
            scriptURL: URL(string: "https://repos.example.com/community/stale.js")!,
            isEnabled: true,
            installedAt: installedAt
        )
        try await profileManager.upsertPlugin(existing)
        try await profileManager.upsertPlugin(stale)
        try repositoryManager.saveScript(Data("stale".utf8), for: "plugin.stale")

        let synced = try await repositoryManager.syncRepository(repository, into: profileManager)
        XCTAssertEqual(synced.count, 1)
        let plugin = try XCTUnwrap(synced.first)
        XCTAssertEqual(plugin.name, "Alpha v2")
        XCTAssertEqual(plugin.version, "2.0.0")
        XCTAssertEqual(plugin.author, "Bob")
        XCTAssertEqual(plugin.scriptURL.absoluteString, "https://repos.example.com/community/alpha.js")
        XCTAssertFalse(plugin.isEnabled, "Re-sync must preserve the user's enabled toggle")
        XCTAssertEqual(plugin.installedAt, installedAt)

        XCTAssertEqual(profileManager.plugins.map(\.id), ["plugin.alpha"])
        let storedRepository = try XCTUnwrap(profileManager.pluginRepositories.first)
        XCTAssertEqual(storedRepository.name, "Community Repo")
        XCTAssertNotNil(storedRepository.lastRefreshedAt)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: repositoryManager.cachedScriptURL(for: "plugin.stale").path)
        )
    }

    func testFetchManifestThrowsOnHTTPError() async throws {
        MockURLProtocol.setHandler { _ in .json("{}", status: 500) }
        let manager = PluginRepositoryManager(session: MockURLProtocol.makeSession())
        do {
            _ = try await manager.fetchRepositoryManifest(
                from: URL(string: "https://repos.example.com/manifest.json")!
            )
            XCTFail("Expected HTTP error")
        } catch let error as PluginRepositoryError {
            XCTAssertEqual(error, .httpStatus(500))
        }
    }
}
