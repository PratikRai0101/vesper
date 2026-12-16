import XCTest
@testable import Vesper

/// A delay that ignores task cancellation, simulating a slow network response
/// that still lands after the caller moved on.
private func nonCancellableDelay(_ seconds: TimeInterval) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
            continuation.resume()
        }
    }
}

@MainActor
final class SearchLoaderTests: XCTestCase {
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

    private static let tmdbMatrix = Title(tmdbID: 603, name: "The Matrix")
    private static let cinemetaMatrix = Title(
        tmdbID: CinemetaFallbackClient.fallbackTMDBID(for: "tt0133093"),
        externalIDs: ExternalIDs(imdbID: "tt0133093"),
        name: "The Matrix",
        kind: .movie
    )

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

    // MARK: - Cinemeta hedge and TMDB upgrade

    func testCinemetaAppearsWhileTMDBHangsThenUpgradesForSameQuery() async {
        let cinemetaQueries = Locked<[String]>([])
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in
                try await Task.sleep(nanoseconds: 450_000_000)
                return [Self.tmdbMatrix]
            },
            cinemetaSearch: { query in
                cinemetaQueries.mutate { $0.append(query) }
                return [Self.cinemetaMatrix]
            },
            debounceDelay: 0.01,
            cinemetaDelay: 0.05
        )

        loader.queryChanged("  matrix  ")
        XCTAssertTrue(loader.isSearching)
        await expectEventually {
            loader.results == [Self.cinemetaMatrix] && loader.isShowingCinemeta
        }
        XCTAssertEqual(cinemetaQueries.value, ["matrix"])
        XCTAssertTrue(loader.isSearching, "TMDB is still in flight while Cinemeta is shown")

        await expectEventually {
            loader.results == [Self.tmdbMatrix] && !loader.isShowingCinemeta && !loader.isSearching
        }
        XCTAssertEqual(loader.completedQuery, "matrix")
        XCTAssertNil(loader.errorMessage)
        XCTAssertTrue(loader.hasCompleted)
    }

    func testCinemetaResultsRemainWhenTMDBFails() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in
                try await Task.sleep(nanoseconds: 60_000_000)
                throw URLError(.cannotConnectToHost)
            },
            cinemetaSearch: { _ in [Self.cinemetaMatrix] },
            debounceDelay: 0.01,
            cinemetaDelay: 0.03
        )

        loader.queryChanged("matrix")
        await expectEventually {
            loader.results == [Self.cinemetaMatrix] && loader.hasCompleted && !loader.isSearching
        }
        XCTAssertTrue(loader.isShowingCinemeta)
        XCTAssertNil(loader.errorMessage)
        XCTAssertEqual(loader.completedQuery, "matrix")
    }

    func testFastTMDBAnswerSkipsCinemetaRequest() async {
        let cinemetaCalls = Locked(0)
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in [Self.tmdbMatrix] },
            cinemetaSearch: { _ in
                cinemetaCalls.mutate { $0 += 1 }
                return [Self.cinemetaMatrix]
            },
            debounceDelay: 0,
            cinemetaDelay: 0.3
        )

        loader.queryChanged("matrix")
        await expectEventually {
            loader.results == [Self.tmdbMatrix] && !loader.isSearching
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(cinemetaCalls.value, 0, "Cinemeta must not be queried once TMDB already answered")
        XCTAssertEqual(loader.results, [Self.tmdbMatrix])
        XCTAssertFalse(loader.isShowingCinemeta)
    }

    func testEmptyTMDBResultIsAuthoritativeAndCompletesWithoutError() async {
        let cinemetaCalls = Locked(0)
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in [] },
            cinemetaSearch: { _ in
                cinemetaCalls.mutate { $0 += 1 }
                return [Self.cinemetaMatrix]
            },
            debounceDelay: 0,
            cinemetaDelay: 0.3
        )

        loader.queryChanged("zzzz")
        await expectEventually {
            loader.hasCompleted && !loader.isSearching
        }
        XCTAssertTrue(loader.results.isEmpty)
        XCTAssertNil(loader.errorMessage)
        XCTAssertTrue(loader.hasCompleted, "Empty TMDB results are a completed 'no results' state")
        XCTAssertEqual(loader.completedQuery, "zzzz")
        XCTAssertFalse(loader.isShowingCinemeta)
        XCTAssertEqual(cinemetaCalls.value, 0)
    }

    // MARK: - Generation safety

    func testStaleQueryCannotOverwriteNewerQuery() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { query in
                if query == "old" {
                    // Ignores cancellation so the stale answer really lands late.
                    await nonCancellableDelay(0.35)
                    return [Title(tmdbID: 1, name: "Old Result")]
                }
                return [Title(tmdbID: 2, name: "New Result")]
            },
            cinemetaSearch: { _ in [Title(tmdbID: -1, name: "Cinemeta Result")] },
            debounceDelay: 0.01,
            cinemetaDelay: 0.5
        )

        loader.queryChanged("old")
        await expectEventually { loader.isSearching && loader.lastQuery == "old" }
        try? await Task.sleep(nanoseconds: 50_000_000)

        loader.queryChanged("new")
        await expectEventually(timeout: 0.3) {
            loader.results.map(\.name) == ["New Result"] && !loader.isSearching
        }
        XCTAssertEqual(loader.completedQuery, "new")

        try? await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(loader.results.map(\.name), ["New Result"])
        XCTAssertEqual(loader.completedQuery, "new")
        XCTAssertFalse(loader.isSearching)
        XCTAssertFalse(loader.isShowingCinemeta)
    }

    // MARK: - Loading flag and cancellation

    func testIsSearchingClearsAfterCancellation() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in
                await nonCancellableDelay(0.5)
                return [Title(tmdbID: 1, name: "Late TMDB")]
            },
            cinemetaSearch: { _ in
                await nonCancellableDelay(0.5)
                return [Title(tmdbID: -1, name: "Late Cinemeta")]
            },
            debounceDelay: 0,
            cinemetaDelay: 0.02
        )

        loader.queryChanged("matrix")
        XCTAssertTrue(loader.isSearching)
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(loader.isSearching)

        loader.cancel()
        XCTAssertFalse(loader.isSearching)

        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertFalse(loader.isSearching)
        XCTAssertTrue(loader.results.isEmpty)
        XCTAssertFalse(loader.isShowingCinemeta)
    }

    func testClearingQueryResetsStateAndIgnoresInFlightResults() async {
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in
                await nonCancellableDelay(0.2)
                return [Title(tmdbID: 1, name: "Late TMDB")]
            },
            cinemetaSearch: { _ in
                await nonCancellableDelay(0.2)
                return [Title(tmdbID: -1, name: "Late Cinemeta")]
            },
            debounceDelay: 0,
            cinemetaDelay: 0.02
        )

        loader.queryChanged("matrix")
        XCTAssertTrue(loader.isSearching)
        loader.queryChanged("   ")
        XCTAssertFalse(loader.isSearching)
        XCTAssertEqual(loader.lastQuery, "")
        XCTAssertTrue(loader.results.isEmpty)
        XCTAssertNil(loader.errorMessage)

        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(loader.results.isEmpty)
        XCTAssertFalse(loader.isSearching)
    }

    // MARK: - Errors and retry

    func testBothSourcesFailingShowsErrorAndRetryRecovers() async {
        let shouldFail = Locked(true)
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in
                if shouldFail.value { throw URLError(.cannotConnectToHost) }
                return [Self.tmdbMatrix]
            },
            cinemetaSearch: { _ in
                if shouldFail.value { throw URLError(.notConnectedToInternet) }
                return [Self.cinemetaMatrix]
            },
            debounceDelay: 0.01,
            cinemetaDelay: 0.03
        )

        loader.queryChanged("matrix")
        await expectEventually {
            loader.errorMessage != nil && !loader.isSearching
        }
        XCTAssertTrue(loader.results.isEmpty)
        XCTAssertFalse(loader.isShowingCinemeta)
        XCTAssertTrue(loader.hasCompleted)
        let message = loader.errorMessage ?? ""
        XCTAssertTrue(message.contains("TMDB search failed"), message)
        XCTAssertTrue(message.contains("Cinemeta fallback failed"), message)

        shouldFail.set(false)
        loader.retry()
        XCTAssertTrue(loader.isSearching)
        XCTAssertNil(loader.errorMessage)
        await expectEventually {
            loader.results == [Self.tmdbMatrix] && !loader.isSearching
        }
        XCTAssertNil(loader.errorMessage)
        XCTAssertFalse(loader.isShowingCinemeta)
        XCTAssertEqual(loader.completedQuery, "matrix")
    }

    func testWithoutTMDBKeyOnlyCinemetaIsUsedAndItsFailureIsReported() async {
        let tmdbCalls = Locked(0)
        let shouldFail = Locked(false)
        let loader = SearchLoader(
            tmdbKeyProvider: { "   " },
            tmdbSearch: { _ in
                tmdbCalls.mutate { $0 += 1 }
                return [Self.tmdbMatrix]
            },
            cinemetaSearch: { _ in
                if shouldFail.value { throw URLError(.cannotFindHost) }
                return [Self.cinemetaMatrix]
            },
            debounceDelay: 0.01,
            cinemetaDelay: 0.5
        )

        loader.queryChanged("matrix")
        await expectEventually {
            loader.results == [Self.cinemetaMatrix] && !loader.isSearching
        }
        XCTAssertTrue(loader.isShowingCinemeta)
        XCTAssertNil(loader.errorMessage)
        XCTAssertEqual(tmdbCalls.value, 0)

        shouldFail.set(true)
        loader.submit("other")
        await expectEventually {
            loader.errorMessage != nil && !loader.isSearching
        }
        XCTAssertTrue(loader.results.isEmpty)
        XCTAssertTrue(loader.errorMessage?.contains("Cinemeta") == true)
        XCTAssertEqual(tmdbCalls.value, 0)
    }

    // MARK: - Keyboard submit

    func testSubmitSkipsDebounceAndSearchesImmediately() async {
        let tmdbCalls = Locked(0)
        let loader = SearchLoader(
            tmdbKeyProvider: { "test-key" },
            tmdbSearch: { _ in
                tmdbCalls.mutate { $0 += 1 }
                return [Self.tmdbMatrix]
            },
            cinemetaSearch: { _ in [Self.cinemetaMatrix] },
            debounceDelay: 1.0,
            cinemetaDelay: 0.5
        )

        loader.queryChanged("matrix")
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(tmdbCalls.value, 0, "Live typing should still be debouncing")
        XCTAssertTrue(loader.isSearching)

        loader.submit("matrix")
        await expectEventually(timeout: 0.5) {
            loader.results == [Self.tmdbMatrix] && !loader.isSearching
        }
        XCTAssertEqual(tmdbCalls.value, 1)

        // The cancelled debounced task must not start a second request later.
        try? await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertEqual(tmdbCalls.value, 1)
    }
}
