import XCTest
@testable import Vesper

@MainActor
final class SpySilentAudioDriver: SilentAudioDriver {
    var isRunning = false
    var startCount = 0
    var stopCount = 0
    var shouldThrow = false

    func start() throws {
        startCount += 1
        if shouldThrow {
            throw SilentAudioDriverError.audioFormatUnavailable
        }
        isRunning = true
    }

    func stop() {
        stopCount += 1
        isRunning = false
    }
}

@MainActor
final class BackgroundDownloadKeepAliveTests: XCTestCase {
    func testActivatesOnlyWithActiveDownloadsAndEnabled() {
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)

        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(keepAlive.shouldBeActive)
        XCTAssertEqual(driver.startCount, 0)

        keepAlive.hasActiveDownloads = true
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertTrue(keepAlive.shouldBeActive)
        XCTAssertTrue(driver.isRunning)
        XCTAssertEqual(driver.startCount, 1)

        // Re-setting the same value does not restart the driver.
        keepAlive.hasActiveDownloads = true
        XCTAssertEqual(driver.startCount, 1)

        // Disabling stops immediately.
        keepAlive.isEnabled = false
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(driver.stopCount, 1)

        // Re-enabling with active downloads starts again.
        keepAlive.isEnabled = true
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertTrue(driver.isRunning)
        XCTAssertEqual(driver.startCount, 2)

        // Queue draining stops immediately.
        keepAlive.hasActiveDownloads = false
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(driver.stopCount, 2)

        // Disabled from the start: active downloads alone never activate.
        let disabledDriver = SpySilentAudioDriver()
        let disabledKeepAlive = BackgroundDownloadKeepAlive(
            driver: disabledDriver,
            isEnabled: false
        )
        disabledKeepAlive.hasActiveDownloads = true
        XCTAssertFalse(disabledKeepAlive.isActive)
        XCTAssertFalse(disabledDriver.isRunning)
        XCTAssertEqual(disabledDriver.startCount, 0)
    }

    func testSuspendsForVideoPlaybackAndResumesAfterward() {
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        keepAlive.hasActiveDownloads = true
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertEqual(driver.startCount, 1)

        keepAlive.suspendForVideoPlayback()
        XCTAssertTrue(keepAlive.isSuspendedForVideoPlayback)
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(driver.stopCount, 1)

        // Suspending twice is idempotent.
        keepAlive.suspendForVideoPlayback()
        XCTAssertEqual(driver.stopCount, 1)

        keepAlive.resumeAfterVideoPlayback()
        XCTAssertFalse(keepAlive.isSuspendedForVideoPlayback)
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertTrue(driver.isRunning)
        XCTAssertEqual(driver.startCount, 2)

        // If the queue drained while video played, resuming keeps silent audio off.
        keepAlive.suspendForVideoPlayback()
        keepAlive.hasActiveDownloads = false
        keepAlive.resumeAfterVideoPlayback()
        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(driver.startCount, 2)
    }

    func testDriverFailureKeepsKeepAliveInactive() {
        let driver = SpySilentAudioDriver()
        driver.shouldThrow = true
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        keepAlive.hasActiveDownloads = true

        XCTAssertFalse(keepAlive.isActive)
        XCTAssertFalse(driver.isRunning)
        XCTAssertNotNil(keepAlive.lastErrorMessage)
        XCTAssertEqual(driver.startCount, 1)

        driver.shouldThrow = false
        keepAlive.isEnabled = false
        keepAlive.isEnabled = true
        XCTAssertTrue(keepAlive.isActive)
        XCTAssertTrue(driver.isRunning)
        XCTAssertNil(keepAlive.lastErrorMessage)
    }

    func testAnInterruptionStopsItUntilTheAudioIsFree() {
        let driver = SpySilentAudioDriver()
        let keepAlive = BackgroundDownloadKeepAlive(driver: driver, isEnabled: true)
        var changes: [Bool] = []
        keepAlive.onActiveChange = { [unowned keepAlive] in changes.append(keepAlive.isActive) }
        keepAlive.hasActiveDownloads = true
        keepAlive.audioWasInterrupted()
        XCTAssertFalse(driver.isRunning)
        keepAlive.recoverFromInterruption()
        XCTAssertTrue(driver.isRunning)
        XCTAssertEqual(changes, [true, false, true])
    }
}
