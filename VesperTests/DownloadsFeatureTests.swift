import XCTest
import Observation
@testable import Vesper

@MainActor
@Observable
private final class FakeDownloadsDriver: DownloadsDriving {
    var downloads: [DownloadItem] = []
    var liveTransferStats: [String: DownloadLiveStats] = [:]
    var pausedIDs: [String] = []
    var resumedIDs: [String] = []
    var deletedIDs: [String] = []

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init() {}

    func pause(id: String) async throws { pausedIDs.append(id) }
    func resume(id: String) async throws { resumedIDs.append(id) }
    func delete(id: String) async throws { deletedIDs.append(id) }
    func localPlaybackURL(titleID: String, episodeID: String?) -> URL? {
        URL(fileURLWithPath: "/tmp/\(titleID).mp4")
    }
}

@MainActor
final class DownloadsFeatureTests: XCTestCase {
    func testFreeSpaceIsKnownBeforeTheFolderExists() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("Not made yet")
        let free = try XCTUnwrap(DirectDownloadRules.availableDiskBytes(at: missing))
        XCTAssertGreaterThan(free, 0)
    }

    func testAThreeHeadingCountsTheCardsThatAreThere() {
        let text = "Three ready without internet"
        XCTAssertEqual(VesperThree.heading(text, count: 1), "One ready without internet")
        XCTAssertEqual(VesperThree.heading(text, count: 2), "Two ready without internet")
        XCTAssertEqual(VesperThree.heading(text, count: 3), text)
        XCTAssertEqual(VesperThree.heading("Up next", count: 1), "Up next")
    }

    private let profileID = UUID(uuidString: "66666666-6666-6666-6666-666666666666")!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func movie(_ id: Int, _ name: String, runtime: Int? = 100) -> Title {
        Title(tmdbID: id, name: name, kind: .movie, runtimeMinutes: runtime)
    }

    private func series(_ id: Int, _ name: String) -> Title {
        Title(tmdbID: id, name: name, kind: .series)
    }

    private func download(
        _ id: String,
        title: Title,
        episodeID: String? = nil,
        displayName: String? = nil,
        state: DownloadState = .completed,
        downloaded: Int64 = 0,
        total: Int64 = 0,
        secondsAgo: Double = 0,
        waitingReason: String? = nil,
        errorMessage: String? = nil,
        isTorrent: Bool = false
    ) -> DownloadItem {
        DownloadItem(
            id: id,
            titleID: title.id,
            episodeID: episodeID,
            displayName: displayName ?? title.name,
            infoHash: isTorrent ? "hash-\(id)" : nil,
            magnetURI: isTorrent ? "magnet:?xt=urn:btih:\(id)" : nil,
            outputPath: "/tmp/\(id).mp4",
            totalBytes: total,
            downloadedBytes: downloaded,
            state: state,
            createdAt: now.addingTimeInterval(-secondsAgo - 60),
            completedAt: state == .completed ? now.addingTimeInterval(-secondsAgo) : nil,
            errorMessage: errorMessage,
            waitingReason: waitingReason
        )
    }

    private func metadata(_ title: Title, episode: Episode? = nil) -> DownloadMetadata {
        DownloadMetadata(title: title, episode: episode)
    }

    // MARK: - Row detail copy

    func testDownloadingDetailHasSizeSpeedAndPeersOnlyForTorrents() {
        let title = movie(1, "Charge", runtime: 4)
        let torrent = download(
            "torrent",
            title: title,
            state: .downloading,
            downloaded: 412_000_000,
            total: 690_000_000,
            isTorrent: true
        )
        let stats = DownloadLiveStats(
            downloadSpeedBps: 6_200_000,
            uploadSpeedBps: 0,
            livePeers: 38,
            seenPeers: 40
        )
        XCTAssertEqual(
            DownloadDetail.text(for: torrent, stats: stats, activeDownloadName: nil),
            "412 of 690 MB · 6.2 MB/s · 38 peers"
        )
        XCTAssertEqual(
            DownloadDetail.text(for: torrent, stats: stats, activeDownloadName: nil)
                .contains("peer"),
            true
        )

        let direct = download(
            "direct",
            title: title,
            state: .downloading,
            downloaded: 412_000_000,
            total: 690_000_000,
            isTorrent: false
        )
        XCTAssertEqual(
            DownloadDetail.text(for: direct, stats: stats, activeDownloadName: nil),
            "412 of 690 MB · 6.2 MB/s"
        )
    }

    func testPausedQueuedAndFailedDetail() {
        let title = movie(2, "Cosmos Laundromat")
        let paused = download(
            "paused",
            title: title,
            state: .paused,
            downloaded: 180_000_000,
            total: 1_100_000_000
        )
        XCTAssertEqual(
            DownloadDetail.text(for: paused, stats: nil, activeDownloadName: nil),
            "Paused · 180 MB of 1.1 GB"
        )

        let queued = download("queued", title: title, state: .queued)
        XCTAssertEqual(
            DownloadDetail.text(for: queued, stats: nil, activeDownloadName: "Charge"),
            "Waiting for Charge"
        )
        let vpn = download(
            "vpn",
            title: title,
            state: .queued,
            waitingReason: "Waiting for a VPN connection. P2P is set to VPN only in Settings."
        )
        XCTAssertEqual(
            DownloadDetail.text(for: vpn, stats: nil, activeDownloadName: "Charge"),
            "Waiting for a VPN connection. P2P is set to VPN only in Settings."
        )

        let failed = download(
            "failed",
            title: title,
            state: .failed,
            downloaded: 20_000_000,
            total: 690_000_000,
            errorMessage: "Not enough free space. Free up 2 GB more to start this Download."
        )
        XCTAssertEqual(
            DownloadDetail.text(for: failed, stats: nil, activeDownloadName: nil),
            "Not enough free space. Free up 2 GB more to start this Download."
        )
    }

    // MARK: - Three ready without internet

    func testThreeReadyWithoutInternetFinishNextEpisodeNotStarted() {
        let spring = movie(1, "Spring", runtime: 8)
        let caminandes = series(2, "Caminandes")
        let elElephants = movie(3, "Elephants Dream", runtime: 11)
        let coffee = movie(4, "Coffee Run", runtime: 3)

        let episode1 = Episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 1, name: "Episode 1", runtimeMinutes: 2)
        let episode2 = Episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 2, name: "Episode 2", runtimeMinutes: 2)
        let episode3 = Episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 3, name: "Caminandes 3: Llamigos", runtimeMinutes: 2)

        let springItem = download("spring", title: spring, downloaded: 10, total: 10, secondsAgo: 10)
        let ep1 = download("ep1", title: caminandes, episodeID: "\(caminandes.id):s1e1", displayName: "Caminandes S1E1", secondsAgo: 30)
        let ep2 = download("ep2", title: caminandes, episodeID: "\(caminandes.id):s1e2", displayName: "Caminandes S1E2", secondsAgo: 20)
        let ep3 = download("ep3", title: caminandes, episodeID: "\(caminandes.id):s1e3", displayName: "Caminandes S1E3", secondsAgo: 15)
        let elephants = download("elephants", title: elElephants, secondsAgo: 1)
        let coffeeItem = download("coffee", title: coffee, secondsAgo: 5)
        let unfinished = download("wip", title: movie(9, "Working"), state: .downloading, downloaded: 1, total: 2)

        let downloads = [springItem, ep1, ep2, ep3, elephants, coffeeItem, unfinished]
        let progress = [
            WatchProgress(
                profileID: profileID,
                target: .title(titleID: spring.id),
                positionSeconds: 300,
                durationSeconds: 600,
                isCompleted: false,
                updatedAt: now
            ),
            WatchProgress(
                profileID: profileID,
                target: .episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 1),
                positionSeconds: 100,
                durationSeconds: 100,
                isCompleted: true,
                updatedAt: now.addingTimeInterval(-50)
            ),
            WatchProgress(
                profileID: profileID,
                target: .episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 2),
                positionSeconds: 100,
                durationSeconds: 100,
                isCompleted: true,
                updatedAt: now.addingTimeInterval(-10)
            )
        ]
        let metadata: [String: DownloadMetadata] = [
            "spring": metadata(spring),
            "ep1": metadata(caminandes, episode: episode1),
            "ep2": metadata(caminandes, episode: episode2),
            "ep3": metadata(caminandes, episode: episode3),
            "elephants": metadata(elElephants),
            "coffee": metadata(coffee)
        ]

        let picks = DownloadsReadyPlanner.picks(
            downloads: downloads,
            progress: progress,
            metadata: metadata
        )
        XCTAssertEqual(picks.count, 3)
        XCTAssertEqual(picks.map(\.kind), [.finish, .nextEpisode, .notStarted])
        XCTAssertEqual(picks[0].displayTitle, "Spring")
        XCTAssertEqual(picks[0].subtitle, "5 min left")
        XCTAssertEqual(picks[0].progress ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(picks[1].displayTitle, "Caminandes 3: Llamigos")
        XCTAssertEqual(picks[1].subtitle, "2 min")
        XCTAssertEqual(picks[2].displayTitle, "Elephants Dream")
        XCTAssertEqual(picks[2].subtitle, "11 min")
        XCTAssertFalse(picks.contains { $0.downloadID == "wip" })
        XCTAssertFalse(picks.contains { $0.downloadID == "coffee" })
    }

    // MARK: - Finished Downloads grouped

    func testFinishedDownloadsGroupSeriesWithTheirEpisodes() {
        let caminandes = series(2, "Caminandes")
        let spring = movie(1, "Spring")
        let ep1 = Episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 1, name: "Episode One", runtimeMinutes: 2)
        let ep2 = Episode(titleID: caminandes.id, seasonNumber: 1, episodeNumber: 2, name: "Episode Two", runtimeMinutes: 2)
        let ep2Item = download("ep2", title: caminandes, episodeID: "\(caminandes.id):s1e2", displayName: "Caminandes S1E2", total: 120_000_000, secondsAgo: 5)
        let ep1Item = download("ep1", title: caminandes, episodeID: "\(caminandes.id):s1e1", displayName: "Caminandes S1E1", total: 100_000_000, secondsAgo: 30)
        let springItem = download("spring", title: spring, total: 214_000_000, secondsAgo: 20)
        let unfinished = download("wip", title: movie(9, "Working"), state: .downloading, downloaded: 10_000_000, total: 50_000_000)

        let metadata: [String: DownloadMetadata] = [
            "ep1": metadata(caminandes, episode: ep1),
            "ep2": metadata(caminandes, episode: ep2),
            "spring": metadata(spring)
        ]
        let groups = DownloadsGrouping.finishedGroups(
            downloads: [ep2Item, ep1Item, springItem, unfinished],
            metadata: metadata
        )
        XCTAssertEqual(groups.count, 2)
        let seriesGroup = groups.first { $0.id == caminandes.id }
        XCTAssertEqual(seriesGroup?.titleName, "Caminandes")
        XCTAssertEqual(seriesGroup?.isSeries, true)
        XCTAssertEqual(seriesGroup?.rows.map(\.displayName), ["Episode One", "Episode Two"])
        XCTAssertEqual(seriesGroup?.rows.first?.detail, "S1 · E1 · 100 MB")
        XCTAssertEqual(seriesGroup?.subtitle, "2 episodes · 220 MB")
        let movieGroup = groups.first { $0.id == spring.id }
        XCTAssertEqual(movieGroup?.isSeries, false)
        XCTAssertEqual(movieGroup?.rows.count, 1)
        XCTAssertEqual(movieGroup?.rows.first?.displayName, "Spring")
        XCTAssertEqual(movieGroup?.rows.first?.detail, "214 MB")
        XCTAssertFalse(groups.contains { $0.id == "tmdb:9" })
    }

    // MARK: - Space on this iPad

    func testSpaceNumbersAndFractions() {
        let spring = movie(1, "Spring")
        let working = movie(2, "Working")
        let downloads = [
            download("spring", title: spring, downloaded: 5_200_000_000, total: 5_200_000_000),
            download("working", title: working, state: .downloading, downloaded: 300_000_000, total: 900_000_000)
        ]
        let snapshot = DownloadSpaceSnapshot.make(
            downloads: downloads,
            cacheBytes: 2_100_000_000,
            cacheLimitBytes: 5_000_000_000,
            freeBytes: 61_000_000_000
        )
        XCTAssertEqual(snapshot.downloadsBytes, 5_500_000_000)
        XCTAssertEqual(snapshot.downloadsText, "5.5 GB")
        XCTAssertEqual(snapshot.cacheText, "2.1 GB of 5 GB")
        XCTAssertEqual(snapshot.freeText, "61 GB")
        let total = 5_500_000_000.0 + 2_100_000_000.0 + 61_000_000_000.0
        XCTAssertEqual(snapshot.downloadsFraction, 5_500_000_000 / total, accuracy: 0.0001)
        XCTAssertEqual(snapshot.cacheFraction, 2_100_000_000 / total, accuracy: 0.0001)
        XCTAssertLessThan(snapshot.downloadsFraction + snapshot.cacheFraction, 1)
    }

    // MARK: - Dialog copy

    func testDialogCopyMatchesTheBoards() {
        let charge = movie(1, "Charge")
        let stopItem = download(
            "charge",
            title: charge,
            displayName: "Charge",
            state: .downloading,
            downloaded: 412_000_000,
            total: 690_000_000
        )
        let stop = DownloadsDialogCopy.stop(stopItem)
        XCTAssertEqual(stop.title, "Stop downloading Charge?")
        XCTAssertEqual(stop.message, "The 412 MB you already have goes too.")
        XCTAssertEqual(stop.destructiveTitle, "Stop and delete")
        XCTAssertEqual(stop.safeTitle, "Keep going")

        let clear = DownloadsDialogCopy.clearCache(cacheBytes: 2_100_000_000)
        XCTAssertEqual(clear.title, "Clear 2.1 GB?")
        XCTAssertEqual(clear.message, "Your next few streams may take longer to start. Downloads stay.")
        XCTAssertEqual(clear.destructiveTitle, "Clear")
        XCTAssertEqual(clear.safeTitle, "Cancel")

        let finished = download(
            "cosmos",
            title: movie(2, "Cosmos Laundromat"),
            displayName: "Cosmos Laundromat",
            downloaded: 1_100_000_000,
            total: 1_100_000_000
        )
        let delete = DownloadsDialogCopy.delete(finished)
        XCTAssertEqual(delete.title, "Delete Cosmos Laundromat?")
        XCTAssertEqual(delete.message, "The 1.1 GB saved on this iPad goes too.")
        XCTAssertEqual(delete.destructiveTitle, "Delete")
        XCTAssertEqual(delete.safeTitle, "Keep")

        XCTAssertEqual(
            DownloadsDialogCopy.emptyMessage(freeBytes: 68_000_000_000),
            "Download something before a flight or a weak connection. You have 68\u{00A0}GB free."
        )
        XCTAssertEqual(
            DownloadSpaceSnapshot.freeSpaceText(73_940_000_000),
            "74 GB"
        )
        XCTAssertEqual(
            DownloadSpaceSnapshot.freeSpaceText(3_200_000_000),
            "3.2 GB"
        )
    }

    // MARK: - Worth taking with you

    func testWorthTakingShowsSizesOnlyWhenKnown() {
        let film = movie(1, "Elephants Dream", runtime: 11)
        let seriesTitle = Title(tmdbID: 2, name: "Caminandes", kind: .series, numberOfSeasons: 1)
        let cosmos = movie(3, "Cosmos Laundromat", runtime: 12)
        let pool = [film, seriesTitle, cosmos].map { title in
            RankedTitle(
                identity: TitleIdentity(title: title),
                title: title,
                features: TitleTasteFeatures.base(from: title),
                score: 0.9,
                featureSimilarity: 0.5,
                negativePenalty: 0,
                seedAffinity: 0.5,
                ratingQuality: 0.5,
                recency: 0.5,
                reason: .popularPick
            )
        }
        let remembered = [
            RememberedStream.forTesting(titleID: film.id, sizeBytes: 214_000_000),
            RememberedStream.forTesting(titleID: seriesTitle.id, episodeID: "\(seriesTitle.id):s1e1", sizeBytes: 90_000_000)
        ]
        let suggestions = DownloadSuggestions.worthTaking(
            rankedPool: pool,
            state: ProfileState(),
            rememberedStreams: remembered
        )
        XCTAssertEqual(suggestions.count, 3)
        XCTAssertEqual(suggestions[0].eyebrow, "214 MB")
        XCTAssertEqual(suggestions[0].subtitle, "11 min")
        // An Episode size is not shown as a whole-series size.
        XCTAssertEqual(suggestions[1].eyebrow, "Whole series")
        XCTAssertEqual(suggestions[1].subtitle, "1 season")
        XCTAssertEqual(suggestions[2].eyebrow, "Film")
        XCTAssertEqual(suggestions[2].subtitle, "12 min")
    }

    // MARK: - Only the moving row updates

    func testProgressTicksUpdateOnlyTheMovingRow() async {
        let charge = movie(1, "Charge", runtime: 4)
        let cosmos = movie(2, "Cosmos Laundromat", runtime: 12)
        let coffee = movie(3, "Coffee Run", runtime: 3)
        let spring = movie(4, "Spring", runtime: 8)

        let driver = FakeDownloadsDriver()
        let chargeItem = download("charge", title: charge, state: .downloading, downloaded: 400_000_000, total: 690_000_000, isTorrent: true)
        let cosmosItem = download("cosmos", title: cosmos, state: .paused, downloaded: 180_000_000, total: 1_100_000_000)
        let coffeeItem = download("coffee", title: coffee, state: .queued)
        let springItem = download("spring", title: spring, total: 214_000_000, secondsAgo: 100)
        driver.downloads = [chargeItem, cosmosItem, coffeeItem, springItem]
        driver.liveTransferStats = [
            "charge": DownloadLiveStats(downloadSpeedBps: 6_200_000, uploadSpeedBps: 0, livePeers: 38, seenPeers: 40)
        ]

        let metadataByID: [String: DownloadMetadata] = [
            "charge": metadata(charge),
            "cosmos": metadata(cosmos),
            "coffee": metadata(coffee),
            "spring": metadata(spring)
        ]
        let driving: DownloadsDriving = driver
        let model = DownloadsModel()
        model.configure(
            driver: driving,
            resolveMetadata: { item in metadataByID[item.id] ?? .fallback(for: item) },
            progressProvider: { [] },
            cacheProvider: { (2_100_000_000, 5_000_000_000) },
            freeBytesProvider: { 61_000_000_000 }
        )

        let task = Task { await model.run() }
        defer { task.cancel() }
        await waitUntil {
            model.onTheWay.count == 3 && model.readyPicks.count == 1
                && model.readyPicks.first?.subtitle == "8 min"
                && model.finishedGroups.count == 1 && !model.space.cacheText.isEmpty
        }
        try? await Task.sleep(nanoseconds: 50_000_000)

        let structure = model.structurePublishes
        let space = model.spacePublishes
        let finished = model.finishedPublishes
        let ready = model.readyPublishes
        let chargeRow = model.onTheWay.first { $0.id == "charge" }!
        let cosmosRow = model.onTheWay.first { $0.id == "cosmos" }!
        let coffeeRow = model.onTheWay.first { $0.id == "coffee" }!
        let rowIdentities = model.onTheWay.map { ObjectIdentifier($0) }
        let chargeRevision = chargeRow.detailRevision
        let cosmosRevision = cosmosRow.detailRevision
        let coffeeRevision = coffeeRow.detailRevision
        XCTAssertEqual(coffeeRow.detailText, "Waiting for Charge")
        XCTAssertEqual(cosmosRow.detailText, "Paused · 180 MB of 1.1 GB")

        // Tick progress and speed ten times, as the DownloadManager does.
        for tick in 1...10 {
            var updated = driver.downloads
            updated[0].downloadedBytes += 10_000_000
            driver.downloads = updated
            driver.liveTransferStats = [
                "charge": DownloadLiveStats(
                    downloadSpeedBps: 6_200_000 + Int64(tick) * 100_000,
                    uploadSpeedBps: 0,
                    livePeers: 38 + tick,
                    seenPeers: 50
                )
            ]
            await waitUntil(timeout: 1.0) { chargeRow.detailRevision > chargeRevision + tick - 1 }
        }

        // Only the moving row changed; nothing else was republished.
        XCTAssertEqual(model.structurePublishes, structure)
        XCTAssertEqual(model.spacePublishes, space)
        XCTAssertEqual(model.finishedPublishes, finished)
        XCTAssertEqual(model.readyPublishes, ready)
        XCTAssertEqual(model.onTheWay.map { ObjectIdentifier($0) }, rowIdentities)
        XCTAssertGreaterThan(chargeRow.detailRevision, chargeRevision)
        XCTAssertEqual(cosmosRow.detailRevision, cosmosRevision)
        XCTAssertEqual(coffeeRow.detailRevision, coffeeRevision)
        XCTAssertTrue(chargeRow.detailText.contains("peers"))
        XCTAssertEqual(cosmosRow.detailText, "Paused · 180 MB of 1.1 GB")

        // Pausing the moving row updates its state without rebuilding the page.
        var paused = driver.downloads
        paused[0].state = .paused
        driver.downloads = paused
        await waitUntil { chargeRow.state == .paused }
        XCTAssertEqual(model.structurePublishes, structure)
        XCTAssertEqual(model.spacePublishes, space)
        XCTAssertEqual(chargeRow.controlLabel, "Resume")
    }

    private func waitUntil(
        timeout: TimeInterval = 2.0,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

private extension RememberedStream {
    static func forTesting(
        titleID: String,
        episodeID: String? = nil,
        sizeBytes: Int64
    ) -> RememberedStream {
        let source = Stream(
            id: "test-\(titleID)",
            source: .direct(url: URL(string: "https://example.com/video.mp4")!),
            sizeBytes: sizeBytes
        )
        let stream = RememberedStream(stream: source, titleID: titleID, episodeID: episodeID)!
        return stream
    }
}
