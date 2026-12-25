import XCTest
@testable import Vesper

@MainActor
final class TitleDetailLoaderTests: XCTestCase {
    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value

        init(_ value: Value) {
            self.stored = value
        }

        var value: Value {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func set(_ newValue: Value) {
            lock.lock()
            stored = newValue
            lock.unlock()
        }

        @discardableResult
        func mutate<R>(_ body: (inout Value) -> R) -> R {
            lock.lock()
            defer { lock.unlock() }
            return body(&stored)
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 2.5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func expectEventually(
        timeout: TimeInterval = 2.5,
        _ condition: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let satisfied = await waitUntil(timeout: timeout, condition)
        XCTAssertTrue(satisfied, file: file, line: line)
    }

    nonisolated private static func details(
        name: String,
        tmdbID: Int,
        imdbID: String? = nil,
        kind: TitleKind = .movie,
        seasons: [SeasonSummary] = []
    ) -> TitleDetails {
        TitleDetails(
            title: Title(
                tmdbID: tmdbID,
                externalIDs: ExternalIDs(imdbID: imdbID),
                name: name,
                kind: kind
            ),
            seasons: seasons
        )
    }

    // MARK: - TMDB first

    func testTMDBFastSuccessSkipsCinemetaAndDoesNotReload() async {
        let cinemetaCalls = Locked(0)
        let tmdbCalls = Locked(0)
        let expected = Self.details(name: "TMDB Fight Club", tmdbID: 550, imdbID: "tt0137523")
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: 550,
                externalIDs: ExternalIDs(imdbID: "tt0137523"),
                name: "Fight Club"
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { tmdbID, kind in
                tmdbCalls.mutate { $0 += 1 }
                XCTAssertEqual(tmdbID, 550)
                XCTAssertEqual(kind, .movie)
                return expected
            },
            tmdbResolveExternalID: { _ in
                XCTFail("Should not resolve external ID for a canonical TMDB Title")
                return nil
            },
            cinemetaDetailsByIMDb: { _, _ in
                cinemetaCalls.mutate { $0 += 1 }
                return Self.details(name: "Cinemeta Fight Club", tmdbID: -42, imdbID: "tt0137523")
            },
            cinemetaDetailsMatching: { _ in
                cinemetaCalls.mutate { $0 += 1 }
                return nil
            },
            // Long, so a busy machine can't let the fallback start first.
            hedgeDelay: 5
        )

        await loader.loadIfNeeded()
        XCTAssertEqual(loader.details, expected)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertFalse(loader.usingCinemetaFallback)
        XCTAssertNil(loader.detailsError)
        XCTAssertEqual(loader.detailsVersion, 1)
        XCTAssertEqual(cinemetaCalls.value, 0)
        XCTAssertEqual(tmdbCalls.value, 1)

        // Calling again keeps existing details and starts no second load.
        await loader.loadIfNeeded()
        XCTAssertEqual(tmdbCalls.value, 1)
        XCTAssertEqual(cinemetaCalls.value, 0)
        XCTAssertEqual(loader.detailsVersion, 1)
    }

    // MARK: - Cinemeta hedge and TMDB upgrade

    func testCinemetaShownWhileTMDBHangsThenUpgradedByTMDB() async {
        let tmdbFinished = Locked(false)
        let cinemetaRequests = Locked<[String]>([])
        let tmdbDetails = Self.details(name: "TMDB Matrix", tmdbID: 603, imdbID: "tt0133093")
        let cinemeta = Self.details(name: "Cinemeta Matrix", tmdbID: -99, imdbID: nil)
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: 603,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix"
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                try await Task.sleep(nanoseconds: 450_000_000)
                tmdbFinished.set(true)
                return tmdbDetails
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { imdbID, kind in
                cinemetaRequests.mutate { $0.append("\(imdbID)|\(kind.rawValue)") }
                return cinemeta
            },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 0.06
        )

        let task = Task { await loader.loadIfNeeded() }
        await expectEventually {
            loader.details?.title.name == "Cinemeta Matrix"
                && loader.usingCinemetaFallback
                && loader.detailsVersion == 1
        }
        XCTAssertTrue(loader.isLoadingDetails, "TMDB is still in flight")
        XCTAssertFalse(tmdbFinished.value)
        XCTAssertNil(loader.detailsError)
        XCTAssertEqual(cinemetaRequests.value, ["tt0133093|movie"])
        // The Cinemeta merge preserves the canonical TMDB identity.
        XCTAssertEqual(loader.details?.title.tmdbID, 603)
        XCTAssertEqual(loader.details?.title.externalIDs.imdbID, "tt0133093")

        await task.value
        XCTAssertTrue(tmdbFinished.value)
        XCTAssertEqual(loader.details, tmdbDetails)
        XCTAssertEqual(loader.detailsVersion, 2)
        XCTAssertFalse(loader.usingCinemetaFallback)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertNil(loader.detailsError)
    }

    func testTMDBFailureStartsCinemetaEarlyWithoutError() async {
        let cinemetaStarted = Locked<Date?>(nil)
        let cinemeta = Self.details(name: "Cinemeta Matrix", tmdbID: -7, imdbID: "tt0133093")
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: 603,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix"
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                try await Task.sleep(nanoseconds: 30_000_000)
                throw TMDBError.unreachable("connection refused")
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in
                cinemetaStarted.set(Date())
                return cinemeta
            },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 2.0
        )

        let start = Date()
        await loader.loadIfNeeded()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(
            elapsed,
            0.8,
            "Cinemeta should start when TMDB fails, not wait for the hedge delay"
        )
        XCTAssertNotNil(cinemetaStarted.value)
        XCTAssertEqual(loader.details?.title.name, "Cinemeta Matrix")
        XCTAssertEqual(loader.details?.title.tmdbID, 603)
        XCTAssertTrue(loader.usingCinemetaFallback)
        XCTAssertNil(loader.detailsError)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertEqual(loader.detailsVersion, 1)
    }

    func testBothSourcesFailingReportsErrorAndReloadRecovers() async {
        let shouldSucceed = Locked(false)
        let tmdbDetails = Self.details(name: "TMDB Matrix", tmdbID: 603)
        let loader = TitleDetailLoader(
            title: Title(tmdbID: 603, name: "The Matrix"),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                if shouldSucceed.value { return tmdbDetails }
                throw TMDBError.unreachable("offline")
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in
                if shouldSucceed.value { return tmdbDetails }
                throw URLError(.cannotConnectToHost)
            },
            cinemetaDetailsMatching: { _ in
                if shouldSucceed.value { return tmdbDetails }
                throw URLError(.cannotConnectToHost)
            },
            hedgeDelay: 0.04
        )

        await loader.loadIfNeeded()
        XCTAssertNil(loader.details)
        XCTAssertEqual(loader.detailsError, "Could not reach TMDB: offline")
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertFalse(loader.usingCinemetaFallback)

        shouldSucceed.set(true)
        await loader.reload()
        XCTAssertEqual(loader.details, tmdbDetails)
        XCTAssertNil(loader.detailsError)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertFalse(loader.usingCinemetaFallback)
        XCTAssertEqual(loader.detailsVersion, 1)
    }

    func testReloadKeepsFallbackVisibleUntilTMDBAnswers() async {
        let attempt = Locked(0)
        let fallback = Self.details(name: "Cinemeta Matrix", tmdbID: -3)
        let tmdbDetails = Self.details(name: "TMDB Matrix", tmdbID: 603)
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: 603,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix"
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                let current = attempt.mutate { value -> Int in
                    value += 1
                    return value
                }
                if current == 1 { throw TMDBError.unreachable("offline") }
                try await Task.sleep(nanoseconds: 300_000_000)
                return tmdbDetails
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in fallback },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 0.02
        )

        await loader.loadIfNeeded()
        XCTAssertEqual(loader.details?.title.name, "Cinemeta Matrix")
        XCTAssertTrue(loader.usingCinemetaFallback)
        XCTAssertEqual(loader.detailsVersion, 1)
        let firstFallback = loader.details

        let reloadTask = Task { await loader.reload() }
        await expectEventually { loader.isLoadingDetails }
        XCTAssertEqual(loader.details, firstFallback, "Fallback stays visible during retry")
        XCTAssertTrue(loader.usingCinemetaFallback)
        XCTAssertNil(loader.detailsError)

        await reloadTask.value
        XCTAssertEqual(loader.details, tmdbDetails)
        XCTAssertFalse(loader.usingCinemetaFallback)
        XCTAssertEqual(loader.detailsVersion, 2)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertNil(loader.detailsError)
    }

    // MARK: - Cinemeta Titles resolved through TMDB

    func testNegativeSyntheticTitleResolvesViaExternalIDAndUpgradesFromCinemeta() async {
        let syntheticID = CinemetaFallbackClient.fallbackTMDBID(for: "tt0133093")
        let resolvedCalls = Locked<[String]>([])
        let detailCalls = Locked<[String]>([])
        let tmdbResolved = Self.details(name: "TMDB Matrix", tmdbID: 603, imdbID: "tt0133093")
        let cinemeta = Self.details(name: "Cinemeta Matrix", tmdbID: syntheticID, imdbID: "tt0133093")
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: syntheticID,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix",
                kind: .movie
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { tmdbID, kind in
                detailCalls.mutate { $0.append("\(tmdbID)|\(kind.rawValue)") }
                return tmdbResolved
            },
            tmdbResolveExternalID: { imdbID in
                resolvedCalls.mutate { $0.append(imdbID) }
                try await Task.sleep(nanoseconds: 300_000_000)
                return Title(
                    tmdbID: 603,
                    externalIDs: ExternalIDs(imdbID: imdbID),
                    name: "The Matrix",
                    kind: .movie
                )
            },
            cinemetaDetailsByIMDb: { _, _ in cinemeta },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 0.05
        )

        let task = Task { await loader.loadIfNeeded() }
        await expectEventually {
            loader.details?.title.name == "Cinemeta Matrix" && loader.usingCinemetaFallback
        }
        XCTAssertEqual(loader.details?.title.tmdbID, syntheticID)
        XCTAssertTrue(detailCalls.value.isEmpty)

        await task.value
        XCTAssertEqual(resolvedCalls.value, ["tt0133093"])
        XCTAssertEqual(detailCalls.value, ["603|movie"])
        XCTAssertEqual(loader.details?.title.name, "TMDB Matrix")
        XCTAssertEqual(loader.details?.title.tmdbID, 603)
        XCTAssertFalse(loader.usingCinemetaFallback)
        XCTAssertEqual(loader.detailsVersion, 2)
        XCTAssertNil(loader.detailsError)
    }

    func testResolveFailureKeepsCinemetaWithSyntheticIdentity() async {
        let syntheticID = CinemetaFallbackClient.fallbackTMDBID(for: "tt0133093")
        let cinemeta = Self.details(name: "Cinemeta Matrix", tmdbID: -999, imdbID: nil)
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: syntheticID,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix"
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                XCTFail("Should not fetch TMDB details without a resolved ID")
                throw TMDBError.invalidResponse
            },
            tmdbResolveExternalID: { _ in
                throw TMDBError.unreachable("offline")
            },
            cinemetaDetailsByIMDb: { _, _ in cinemeta },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 0.04
        )

        await loader.loadIfNeeded()
        XCTAssertEqual(loader.details?.title.name, "Cinemeta Matrix")
        XCTAssertEqual(loader.details?.title.tmdbID, syntheticID)
        XCTAssertEqual(loader.details?.title.externalIDs.imdbID, "tt0133093")
        XCTAssertTrue(loader.usingCinemetaFallback)
        XCTAssertNil(loader.detailsError)
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertEqual(loader.detailsVersion, 1)
    }

    func testResolveNilAndCinemetaFailureReportsResolveError() async {
        let syntheticID = CinemetaFallbackClient.fallbackTMDBID(for: "tt0133093")
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: syntheticID,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix"
            ),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                XCTFail("Should not fetch TMDB details when resolution returns nil")
                throw TMDBError.invalidResponse
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in
                throw CinemetaFallbackError.metaUnavailable
            },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 0.04
        )

        await loader.loadIfNeeded()
        XCTAssertNil(loader.details)
        XCTAssertEqual(
            loader.detailsError,
            "TMDB could not resolve this Title and Cinemeta failed: Cinemeta could not find metadata for this Title."
        )
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertFalse(loader.usingCinemetaFallback)
    }

    // MARK: - No key / Cinemeta only

    func testNoKeyUsesCinemetaByIMDbAndByMatchingWithoutCallingTMDB() async {
        let syntheticID = CinemetaFallbackClient.fallbackTMDBID(for: "tt0133093")
        let imdbDetails = Self.details(name: "Cinemeta IMDb", tmdbID: -5, imdbID: "tt0133093")
        let queries = Locked<[String]>([])
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: syntheticID,
                externalIDs: ExternalIDs(imdbID: "tt0133093"),
                name: "The Matrix"
            ),
            tmdbKeyProvider: { "   " },
            tmdbDetails: { _, _ in
                XCTFail("TMDB must not be called without a key")
                throw TMDBError.missingAPIKey
            },
            tmdbResolveExternalID: { _ in
                XCTFail("TMDB must not be called without a key")
                return nil
            },
            cinemetaDetailsByIMDb: { imdbID, kind in
                queries.mutate { $0.append("imdb:\(imdbID)|\(kind.rawValue)") }
                return imdbDetails
            },
            cinemetaDetailsMatching: { _ in
                queries.mutate { $0.append("unexpected-match") }
                return nil
            },
            hedgeDelay: 1.0
        )
        await loader.loadIfNeeded()
        XCTAssertEqual(loader.details?.title.name, "Cinemeta IMDb")
        XCTAssertEqual(loader.details?.title.tmdbID, syntheticID)
        XCTAssertEqual(loader.details?.title.externalIDs.imdbID, "tt0133093")
        XCTAssertTrue(loader.usingCinemetaFallback)
        XCTAssertNil(loader.detailsError)
        XCTAssertEqual(loader.detailsVersion, 1)

        let matching = Self.details(name: "Cinemeta Match", tmdbID: -7, imdbID: nil)
        let matchingLoader = TitleDetailLoader(
            title: Title(tmdbID: -7, externalIDs: ExternalIDs(), name: "Unknown", kind: .series),
            tmdbKeyProvider: { "" },
            tmdbDetails: { _, _ in
                XCTFail("TMDB must not be called without a key")
                throw TMDBError.missingAPIKey
            },
            tmdbResolveExternalID: { _ in
                XCTFail("TMDB must not be called without a key")
                return nil
            },
            cinemetaDetailsByIMDb: { _, _ in
                XCTFail("No IMDb ID, so matching should be used")
                return nil
            },
            cinemetaDetailsMatching: { title in
                queries.mutate { $0.append("match:\(title.name)|\(title.kind.rawValue)") }
                return matching
            },
            hedgeDelay: 1.0
        )
        await matchingLoader.loadIfNeeded()
        XCTAssertEqual(matchingLoader.details, matching)
        XCTAssertTrue(matchingLoader.usingCinemetaFallback)
        XCTAssertNil(matchingLoader.detailsError)
        XCTAssertEqual(queries.value, ["imdb:tt0133093|movie", "match:Unknown|series"])
    }

    func testNoKeyCinemetaNilReportsMetaUnavailable() async {
        let loader = TitleDetailLoader(
            title: Title(
                tmdbID: -7,
                externalIDs: ExternalIDs(imdbID: "tt404"),
                name: "Missing"
            ),
            tmdbKeyProvider: { "" },
            tmdbDetails: { _, _ in
                XCTFail("TMDB must not be called without a key")
                throw TMDBError.missingAPIKey
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in nil },
            cinemetaDetailsMatching: { _ in nil },
            hedgeDelay: 0.02
        )
        await loader.loadIfNeeded()
        XCTAssertNil(loader.details)
        XCTAssertEqual(
            loader.detailsError,
            CinemetaFallbackError.metaUnavailable.localizedDescription
        )
        XCTAssertFalse(loader.usingCinemetaFallback)
        XCTAssertFalse(loader.isLoadingDetails)
    }

    // MARK: - Cancellation

    private func makeHangingLoader() -> TitleDetailLoader {
        TitleDetailLoader(
            title: Title(tmdbID: 603, name: "The Matrix"),
            tmdbKeyProvider: { "test-key" },
            tmdbDetails: { _, _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return Self.details(name: "TMDB Matrix", tmdbID: 603)
            },
            tmdbResolveExternalID: { _ in nil },
            cinemetaDetailsByIMDb: { _, _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return nil
            },
            cinemetaDetailsMatching: { _ in
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return nil
            },
            hedgeDelay: 0.02
        )
    }

    func testCancelClearsLoadingFlag() async {
        let loader = makeHangingLoader()
        let loadTask = Task { await loader.loadIfNeeded() }
        await expectEventually { loader.isLoadingDetails }
        loader.cancel()
        XCTAssertFalse(loader.isLoadingDetails)
        await loadTask.value
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertNil(loader.details)
        XCTAssertNil(loader.detailsError)
    }

    func testCancellingOwningTaskClearsLoadingFlag() async {
        let loader = makeHangingLoader()
        let task = Task { await loader.loadIfNeeded() }
        await expectEventually { loader.isLoadingDetails }
        task.cancel()
        await task.value
        XCTAssertFalse(loader.isLoadingDetails)
        XCTAssertNil(loader.details)
        XCTAssertNil(loader.detailsError)
    }
}
