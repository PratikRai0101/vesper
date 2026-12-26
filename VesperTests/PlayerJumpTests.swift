import AVFoundation
import KSPlayer
import UIKit
import XCTest
@testable import Vesper

/// Sits between the player and its outputs and notes what was shown and heard.
final class SeekProbe: OutputRenderSourceDelegate {
    struct Event { var at: CFTimeInterval; var time: Double }
    private let source: any OutputRenderSourceDelegate
    private let lock = NSLock()
    private var pictures: [Event] = []
    private var sounds: [Event] = []

    init(_ source: any OutputRenderSourceDelegate) { self.source = source }

    func getVideoOutputRender(force: Bool) -> VideoVTBFrame? { source.getVideoOutputRender(force: force) }
    /// How long the sound hardware takes to start after a seek.
    var soundDelay: CFTimeInterval = 0
    private var silentUntil: CFTimeInterval?
    func getAudioOutputRender() -> AudioFrame? {
        let now = CACurrentMediaTime()
        lock.lock()
        if silentUntil == nil { silentUntil = now + soundDelay }
        let isSilent = now < (silentUntil ?? 0)
        lock.unlock()
        return isSilent ? nil : source.getAudioOutputRender()
    }
    func setAudio(time: CMTime, position: Int64) {
        lock.lock(); sounds.append(Event(at: CACurrentMediaTime(), time: time.seconds)); lock.unlock()
        source.setAudio(time: time, position: position)
    }
    func setVideo(time: CMTime, position: Int64) {
        lock.lock(); pictures.append(Event(at: CACurrentMediaTime(), time: time.seconds)); lock.unlock()
        source.setVideo(time: time, position: position)
    }
    func reset() { lock.lock(); pictures = []; sounds = []; silentUntil = nil; lock.unlock() }
    var events: (pictures: [Event], sounds: [Event]) { lock.lock(); defer { lock.unlock() }; return (pictures, sounds) }
}

/// Plays real films and jumps around in them.
@MainActor
final class PlayerJumpTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = try TorrentTestSupport.makeTemporaryDirectory("jump")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private struct Playback {
        let layer: KSPlayerLayer
        let probe: SeekProbe

        @MainActor func stop() {
            layer.pause()
            layer.player.view?.removeFromSuperview()
            layer.stop()
        }
    }

    private func play(_ url: URL, cache: StreamBlockCache? = nil) async throws -> Playback {
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = nil
        let options = KSPlayerContainerView.Coordinator.makePlaybackOptions(url: url, startTime: 0, headers: [:])
        options.streamCache = cache
        let layer = KSPlayerLayer(url: url, isAutoPlay: true, options: options, delegate: nil)
        let started = await waitUntil(timeout: 15) { layer.player.currentPlaybackTime > 0.3 }
        XCTAssertTrue(started, "the film must start")
        let player = try XCTUnwrap(layer.player as? KSMEPlayer)
        let probe = SeekProbe(try XCTUnwrap(player.videoOutput?.renderSource))
        player.videoOutput?.renderSource = probe
        player.audioOutput.renderSource = probe
        return Playback(layer: layer, probe: probe)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    private func jump(_ playback: Playback, to target: TimeInterval) async throws -> SeekProbe {
        playback.layer.seek(time: target, autoPlay: true) { _ in }
        // After the call, so that the last sound from before is not counted.
        playback.probe.reset()
        let resumed = await waitUntil(timeout: 10) {
            (playback.probe.events.pictures.last?.time ?? 0) > target + 1
                && playback.probe.events.pictures.count > 20
        }
        XCTAssertTrue(resumed, "playback must go on after a jump to \(target)")
        return playback.probe
    }

    /// The sound of an iPad needs a moment to start. The picture used to run
    /// ahead during it and then stood still until the sound had caught up.
    func testPictureAndSoundStartTogetherAfterAJump() async throws {
        let film = try await TestFilm.make(seconds: 40, in: directory)
        let playback = try await play(film)
        defer { playback.stop() }
        playback.probe.soundDelay = 0.3

        for target in [27.0, 14.0, 8.0] {
            let events = try await jump(playback, to: target).events
            let sound = try XCTUnwrap(events.sounds.first)
            XCTAssertEqual(sound.time, target, accuracy: 0.2, "sound must start where asked")
            XCTAssertEqual(try XCTUnwrap(events.pictures.first).time, target, accuracy: 0.2,
                           "the picture must start where asked")
            // Only the first new picture may show before the sound.
            XCTAssertLessThanOrEqual(events.pictures.filter { $0.at < sound.at }.count, 1)
            let running = events.pictures.filter { $0.at >= sound.at }
            XCTAssertLessThan(try XCTUnwrap(running.first).at - sound.at, 0.25, "the picture must not start late")
            let longestStop = zip(running, running.dropFirst()).map { $1.at - $0.at }.max() ?? 0
            XCTAssertLessThan(longestStop, 0.3, "the picture stood still while the sound ran")
        }
    }

    /// Pausing must not make the picture race after the clock either.
    func testPictureWaitsForSoundAfterAPause() async throws {
        let film = try await TestFilm.make(seconds: 20, in: directory)
        let playback = try await play(film)
        defer { playback.stop() }
        playback.layer.pause()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let paused = playback.layer.player.currentPlaybackTime
        playback.probe.soundDelay = 0.3
        playback.probe.reset()
        playback.layer.play()
        _ = await waitUntil(timeout: 5) { playback.layer.player.currentPlaybackTime > paused + 0.8 }

        let events = playback.probe.events
        let steps = zip(events.pictures, events.pictures.dropFirst())
        XCTAssertGreaterThan(events.pictures.count, 10)
        XCTAssertLessThan(steps.map { $1.time - $0.time }.max() ?? 9, 0.2, "pictures were skipped")
    }

    /// Going back or ahead inside what was already fetched must not fetch it
    /// again.
    func testJumpInsideTheFetchedPartNeedsNoNetwork() async throws {
        let film = try Data(contentsOf: try await TestFilm.make(seconds: 40, in: directory))
        let server = try StreamingTestServer { _ in .init(headers: ["Content-Type": "video/mp4"], body: film) }
        defer { server.stop() }
        let url = server.baseURL.appendingPathComponent("film.mp4")
        let cache = try XCTUnwrap(StreamBlockCache(url: url, directory: directory, capacity: 64 << 20))
        let playback = try await play(url, cache: cache)
        defer { playback.stop() }
        let fetched = await waitUntil(timeout: 10) { (cache.cachedTimes.first?.upperBound ?? 0) > 39 }
        XCTAssertTrue(fetched, "\(cache.cachedTimes)")
        let requests = server.requests.count

        for target in [27.0, 14.0, 31.0] {
            let events = try await jump(playback, to: target).events
            XCTAssertEqual(try XCTUnwrap(events.sounds.first).time, target, accuracy: 0.2)
        }
        XCTAssertEqual(server.requests.count, requests, "the jumps must not fetch anything")
        XCTAssertEqual(cache.cachedTimes.count, 1)
    }
}
