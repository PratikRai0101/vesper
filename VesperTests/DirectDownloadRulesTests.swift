import XCTest
@testable import Vesper

final class DirectDownloadRulesTests: XCTestCase {
    private func httpResponse(
        url: URL,
        status: Int = 200,
        headers: [String: String] = [:]
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
    }

    func testExtensionComesFromContentDispositionThenMIMEThenURLThenStreamName() {
        let url = URL(string: "https://cdn.example.com/download/83b37c52de051f183229c06af3e09319")!

        let disposition = httpResponse(
            url: url,
            headers: ["Content-Disposition": "attachment; filename=\"Film.Name.720p.mp4\""]
        )
        XCTAssertEqual(
            DirectDownloadRules.resolvedFileName(
                response: disposition,
                url: url,
                displayName: "Film",
                streamTitle: nil
            ),
            "Film.Name.720p.mp4"
        )

        let extended = httpResponse(
            url: url,
            headers: ["Content-Disposition": "attachment; filename*=UTF-8''My%20Film%20%282024%29.mkv"]
        )
        XCTAssertEqual(
            DirectDownloadRules.resolvedFileName(
                response: extended,
                url: url,
                displayName: "Film",
                streamTitle: nil
            ),
            "My-Film-_2024_.mkv"
        )

        let mime = httpResponse(url: url, headers: ["Content-Type": "video/x-matroska"])
        XCTAssertEqual(
            DirectDownloadRules.resolvedFileName(
                response: mime,
                url: url,
                displayName: "Film",
                streamTitle: nil
            ),
            "83b37c52de051f183229c06af3e09319.mkv"
        )

        let urlWithExtension = URL(string: "https://cdn.example.com/Film.2024.webm?token=abc")!
        XCTAssertEqual(
            DirectDownloadRules.resolvedFileName(
                response: nil,
                url: urlWithExtension,
                displayName: "Film",
                streamTitle: nil
            ),
            "Film.2024.webm"
        )

        let streamName = httpResponse(
            url: url,
            headers: ["Content-Type": "application/octet-stream"]
        )
        XCTAssertEqual(
            DirectDownloadRules.resolvedFileName(
                response: streamName,
                url: url,
                displayName: "Film",
                streamTitle: "Film.2024.1080p.WEB-DL.mkv"
            ),
            "83b37c52de051f183229c06af3e09319.mkv"
        )

        XCTAssertEqual(
            DirectDownloadRules.resolvedFileName(
                response: nil,
                url: URL(string: "https://cdn.example.com/")!,
                displayName: "My Film",
                streamTitle: nil
            ),
            "My-Film.mkv",
            "mkv is the fallback for video data"
        )
    }

    func testHLSIsRefusedByURLOrContentType() {
        XCTAssertEqual(
            DirectDownloadRules.preflightError(
                for: URL(string: "https://cdn.example.com/live/index.m3u8?token=x")!
            ),
            .hlsPlaylist
        )
        XCTAssertNil(
            DirectDownloadRules.preflightError(
                for: URL(string: "https://cdn.example.com/movie.mp4")!
            )
        )
        XCTAssertTrue(DirectDownloadRules.isHLSContentType("application/vnd.apple.mpegurl"))
        XCTAssertTrue(DirectDownloadRules.isHLSContentType("application/x-mpegURL; charset=utf-8"))
        XCTAssertFalse(DirectDownloadRules.isHLSContentType("video/x-matroska"))

        let failure = DirectDownloadRules.classifyResponse(
            statusCode: 200,
            url: URL(string: "https://cdn.example.com/play")!,
            contentType: "application/vnd.apple.mpegurl"
        )
        XCTAssertEqual(failure, .hlsPlaylist)
        XCTAssertTrue(failure?.message.localizedCaseInsensitiveContains("HLS") == true)
    }

    func testExpiredLinksAndHTTPStatusesAreClassified() {
        let url = URL(string: "https://cdn.example.com/movie")!
        for status in [401, 403, 404, 410] {
            XCTAssertEqual(
                DirectDownloadRules.classifyResponse(
                    statusCode: status,
                    url: url,
                    contentType: "video/mp4"
                ),
                .expiredLink(status)
            )
        }
        XCTAssertEqual(
            DirectDownloadRules.classifyResponse(
                statusCode: 500,
                url: url,
                contentType: "video/mp4"
            ),
            .httpStatus(500)
        )
        XCTAssertNil(
            DirectDownloadRules.classifyResponse(
                statusCode: 206,
                url: url,
                contentType: "video/mp4"
            )
        )
    }

    func testHTMLAndJSONBodiesAreRejected() {
        let html = Data("  <!DOCTYPE html><html><body>Blocked</body></html>".utf8)
        XCTAssertEqual(DirectDownloadRules.validateBody(html), .webPage)
        // WebPageLinks.looksLikeHTML decides, including the XML/MPD exception.
        let mpd = Data("<?xml version=\"1.0\"?><MPD></MPD>".utf8)
        XCTAssertNotEqual(DirectDownloadRules.validateBody(mpd), .webPage)
        XCTAssertEqual(
            DirectDownloadRules.validateBody(Data("{\"error\":\"denied\"}".utf8)),
            .jsonBody
        )
        XCTAssertEqual(
            DirectDownloadRules.validateBody(Data("[1,2,3]".utf8)),
            .jsonBody
        )
        XCTAssertNil(DirectDownloadRules.validateBody(Data([0x1a, 0x45, 0xdf, 0xa3, 0x01])))
        XCTAssertEqual(DirectDownloadRules.validateBody(Data()), .emptyFile)
    }

    func testSpaceMessageSaysHowMuchIsMissing() {
        let message = DirectDownloadRules.spaceFailureMessage(
            requiredBytes: 5_000_000_000,
            availableBytes: 1_000_000_000
        )
        XCTAssertNotNil(message)
        XCTAssertTrue(message?.contains("Free up") == true)
        XCTAssertTrue(message?.contains("GB") == true)
        XCTAssertNil(
            DirectDownloadRules.spaceFailureMessage(
                requiredBytes: 1_000_000_000,
                availableBytes: 2_000_000_000
            )
        )
    }

    @MainActor
    func testSourceStoreIsSeparateProtectedAndExcludedFromBackupExport() async throws {
        let downloadsDirectory = try TorrentTestSupport.makeTemporaryDirectory("direct-store")
        let storeDirectory = try TorrentTestSupport.makeTemporaryDirectory("direct-store-state")
        defer {
            try? FileManager.default.removeItem(at: downloadsDirectory)
            try? FileManager.default.removeItem(at: storeDirectory)
        }
        let profileManager = try await TorrentTestSupport.makeProfileManager(
            baseDirectory: storeDirectory
        )
        let transport = FakeDirectDownloadTransport()
        let manager = DownloadManager(
            profileManager: profileManager,
            torrentEngine: FakeTorrentEngine(),
            backgroundKeepAlive: BackgroundDownloadKeepAlive(
                driver: SpySilentAudioDriver(),
                isEnabled: true
            ),
            directTransport: transport,
            downloadsDirectory: downloadsDirectory,
            directProgressInterval: 0.01,
            directPersistInterval: 0.05
        )
        let url = URL(string: "https://cdn.example.com/video/movie?token=super-secret-token")!
        _ = try await manager.enqueueDirectDownload(
            url: url,
            titleID: "tmdb:42",
            displayName: "Movie 1080p",
            headers: ["X-Auth": "header-secret"]
        )

        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.sourcesFileURL.path))
        let sourceText = String(
            decoding: try Data(contentsOf: store.sourcesFileURL),
            as: UTF8.self
        )
        XCTAssertTrue(sourceText.contains("super-secret-token"))
        XCTAssertTrue(sourceText.contains("header-secret"))

        let resourceValues = try store.sourcesFileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertTrue(resourceValues.isExcludedFromBackup == true)

        let attributes = try FileManager.default.attributesOfItem(atPath: store.sourcesFileURL.path)
        if let protection = attributes[.protectionKey] as? String, !protection.isEmpty {
            XCTAssertFalse(protection.isEmpty)
        }

        let backup = try await profileManager.exportBackup()
        let backupText = String(decoding: backup, as: UTF8.self)
        XCTAssertFalse(backupText.contains("super-secret-token"))
        XCTAssertFalse(backupText.contains("header-secret"))
        XCTAssertFalse(backupText.contains("cdn.example.com"))
        XCTAssertFalse(backupText.contains("X-Auth"))

        // Resume data lives in its own file, not in JSON state.
        store.writeResumeData(Data("resume".utf8), for: "tmdb:42:Movie 1080p")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.resumeFileURL(for: "tmdb:42:Movie 1080p").path))
        let secondBackup = String(decoding: try await profileManager.exportBackup(), as: UTF8.self)
        XCTAssertFalse(secondBackup.contains("resume"))
        let resumeValues = try store.resumeDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertTrue(resumeValues.isExcludedFromBackup == true)
    }


    func testStoreUsesCompleteUntilFirstUserAuthenticationAndReportsLoadState() throws {
        let downloadsDirectory = try TorrentTestSupport.makeTemporaryDirectory("direct-store-protection")
        defer { try? FileManager.default.removeItem(at: downloadsDirectory) }
        let store = DirectDownloadStore(downloadsDirectory: downloadsDirectory)
        XCTAssertEqual(store.loadSources(), .missing)

        let source = DirectDownloadSource(
            itemID: "tmdb:7:Movie",
            url: URL(string: "https://cdn.example.com/movie")!,
            headers: ["X-Token": "secret"],
            displayName: "Movie"
        )
        store.saveSources([source.itemID: source])
        XCTAssertEqual(store.loadSources(), .loaded([source.itemID: source]))

        XCTAssertEqual(
            DirectDownloadStore.fileProtection.rawValue,
            FileProtectionType.completeUntilFirstUserAuthentication.rawValue
        )
        let sourceAttributes = try FileManager.default.attributesOfItem(atPath: store.sourcesFileURL.path)
        if let protection = sourceAttributes[.protectionKey] as? String {
            XCTAssertEqual(protection, DirectDownloadStore.fileProtection.rawValue)
        }

        store.writeResumeData(Data("resume".utf8), for: source.itemID)
        let resumeAttributes = try FileManager.default.attributesOfItem(
            atPath: store.resumeFileURL(for: source.itemID).path
        )
        if let protection = resumeAttributes[.protectionKey] as? String {
            XCTAssertEqual(protection, DirectDownloadStore.fileProtection.rawValue)
        }

        try Data("not-json".utf8).write(to: store.sourcesFileURL)
        XCTAssertEqual(store.loadSources(), .unreadable)
    }

    func testOldDownloadJSONStillDecodesWithoutWaitingReason() throws {
        let oldJSON = """
        {
          "id": "tmdb:1:Movie",
          "titleID": "tmdb:1",
          "displayName": "Movie",
          "outputPath": "/old/container/Downloads/tmdb_1_Movie/83b37c52de051f183229c06af3e09319",
          "totalBytes": 0,
          "downloadedBytes": 0,
          "state": "downloading",
          "createdAt": 0
        }
        """
        let decoder = JSONDecoder()
        let item = try decoder.decode(DownloadItem.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(item.id, "tmdb:1:Movie")
        XCTAssertEqual(item.state, .downloading)
        XCTAssertNil(item.waitingReason)
        XCTAssertNil(item.magnetURI)
        XCTAssertNil(item.infoHash)
        XCTAssertEqual(item.downloadedBytes, 0)
        XCTAssertEqual(item.totalBytes, 0)
    }
}
