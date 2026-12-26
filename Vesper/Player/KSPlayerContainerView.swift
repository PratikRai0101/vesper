import AVFoundation
import AVKit
import KSPlayer
import os
import SwiftUI
import UIKit

/// Converts available process memory into KSPlayer's forward buffer duration.
/// Budgets a quarter of available memory, capped at 400 MB, and converts the
/// byte budget to seconds using the file's average bitrate.
public enum PlayerBufferBudget {
    public static let defaultDuration: TimeInterval = 90
    public static let hardCapBytes: Double = 400 * 1024 * 1024
    public static let durationRange: ClosedRange<TimeInterval> = 30...600

    public static func availableMemoryBytes() -> UInt64 {
        UInt64(os_proc_available_memory())
    }

    public static func budgetBytes(availableMemoryBytes: UInt64) -> Double {
        guard availableMemoryBytes > 0 else { return hardCapBytes }
        return min(Double(availableMemoryBytes) / 4, hardCapBytes)
    }

    public static func maxBufferDuration(
        fileSize: Double,
        duration: TimeInterval,
        availableMemoryBytes: UInt64
    ) -> TimeInterval {
        guard fileSize.isFinite, fileSize > 0,
              duration.isFinite, duration > 0 else {
            return defaultDuration
        }
        let bytesPerSecond = fileSize / duration
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else {
            return defaultDuration
        }
        let seconds = budgetBytes(availableMemoryBytes: availableMemoryBytes) / bytesPerSecond
        return min(durationRange.upperBound, max(durationRange.lowerBound, seconds))
    }
}

/// How much of an online video is kept on disk while it plays.
public enum StreamCacheBudget {
    public static let hardCapBytes: Int64 = 8 * 1024 * 1024 * 1024
    /// Below this it is not worth it.
    public static let minimumBytes: Int64 = 200 * 1024 * 1024

    /// At most a quarter of the free space.
    public static func capacity(freeBytes: Int64) -> Int64? {
        let capacity = min(freeBytes / 4, hardCapBytes)
        return capacity >= minimumBytes ? capacity : nil
    }
}

/// Bridges `PlayerController` to a real `KSPlayerLayer` backed by `KSMEPlayer`
/// and `AVSampleBufferDisplayLayer` (hardware VideoToolbox HDR/Dolby Vision,
/// Spatial Audio, and native floating Picture-in-Picture per ADR-0002).
public struct KSPlayerContainerView: UIViewRepresentable {
    public let controller: PlayerController

    public init(controller: PlayerController) {
        self.controller = controller
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    public func makeUIView(context: Context) -> UIView {
        let surface = PlayerSurfaceView()
        surface.backgroundColor = .black
        surface.clipsToBounds = true
        context.coordinator.attach(container: surface)
        controller.attachEngine(context.coordinator)
        return surface
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.attach(container: uiView)
    }

    public static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    public final class Coordinator: NSObject, KSPlayerLayerDelegate, PlayerEngine {
        private weak var controller: PlayerController?
        private weak var containerView: UIView?
        private var playerLayer: KSPlayerLayer?
        private var audioTrackMap: [String: MediaPlayerTrack] = [:]
        private var subtitleTrackMap: [String: MediaPlayerTrack] = [:]
        private var subtitleInfoMap: [String: any SubtitleInfo] = [:]
        private var selectedEmbeddedSubtitleID: String?
        private var selectedEmbeddedSubtitleInfo: (any SubtitleInfo)?
        private let embeddedSubtitleFeed = EmbeddedSubtitleFeed()
        private var subtitleRefreshTask: Task<Void, Never>?
        private var subtitleRefreshGeneration = 0
        private var storedCurrentTime: TimeInterval = 0
        private var storedDuration: TimeInterval = 0
        private var lastKnownPlaying = false
        private var pausedByViewer = false
        private var currentAspectMode: PlayerAspectMode = .fit
        private var bufferReportTimer: Timer?
        private var knownFileSizeBytes: Double = 0
        private var streamCache: StreamBlockCache?
        private var seekGeneration: UInt64 = 0

        public var volume: Double = 1.0 {
            didSet { playerLayer?.player.playbackVolume = Float(volume) }
        }
        public var isMuted: Bool = false {
            didSet { playerLayer?.player.isMuted = isMuted }
        }
        public var playbackRate: Double = 1.0 {
            didSet { playerLayer?.player.playbackRate = Float(playbackRate) }
        }

        public var currentTime: TimeInterval {
            if let layer = playerLayer, layer.player.isReadyToPlay {
                return layer.player.currentPlaybackTime
            }
            return storedCurrentTime
        }

        public var duration: TimeInterval {
            if let layer = playerLayer, layer.player.duration > 0 {
                return layer.player.duration
            }
            return storedDuration
        }

        public var isPlaying: Bool {
            if let layer = playerLayer {
                return layer.state.isPlaying
            }
            return lastKnownPlaying
        }

        init(controller: PlayerController) {
            self.controller = controller
            super.init()
            Self.configureGlobalOptions()
        }

        deinit {
            bufferReportTimer?.invalidate()
        }

        func attach(container: UIView) {
            containerView = container
            guard let videoView = playerLayer?.player.view else { return }
            if videoView.superview !== container {
                videoView.removeFromSuperview()
                videoView.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(videoView)
                NSLayoutConstraint.activate([
                    videoView.topAnchor.constraint(equalTo: container.topAnchor),
                    videoView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                    videoView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                    videoView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                ])
            }
        }

        private static func configureGlobalOptions() {
            KSOptions.canBackgroundPlay = true
            KSOptions.isAutoPlay = true
            KSOptions.isSecondOpen = true
            // Our SeekStart decides per jump whether the exact time is quick to
            // reach, so KSPlayer's own accurate mode stays off.
            KSOptions.isAccurateSeek = false
            KSOptions.hardwareDecode = true
            KSOptions.preferredForwardBufferDuration = 2.0
            KSOptions.maxBufferDuration = PlayerBufferBudget.defaultDuration
            KSOptions.canStartPictureInPictureAutomaticallyFromInline = true
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = nil
        }

        /// Builds per-playback `KSOptions` tuned for fast startup, keep-alive
        /// Range reuse, and weak-network recovery.
        static func makePlaybackOptions(
            url: URL,
            startTime: TimeInterval,
            headers: [String: String]
        ) -> KSOptions {
            let options = KSOptions()
            // `.plane` selects the AVSampleBufferDisplayLayer rendering path so
            // native PiP and HDR/Dolby Vision stay in one pipeline.
            options.display = .plane
            options.hardwareDecode = true
            options.isSecondOpen = true
            options.isAccurateSeek = false
            options.canStartPictureInPictureAutomaticallyFromInline = true
            options.autoSelectEmbedSubtitle = true
            options.isSeekImageSubtitle = true
            // Start playback after only ~2s of buffer, then fill ahead up to
            // the memory-budgeted duration applied once size is known.
            options.preferredForwardBufferDuration = 2.0
            options.maxBufferDuration = PlayerBufferBudget.defaultDuration
            options.startPlayTime = max(0, startTime)

            // FFmpeg (KSMEPlayer) format/network tuning:
            // - probesize/analyzeduration: fast 1 MB / 1s header probe.
            // - multiple_requests: reuse HTTP keep-alive sockets across Range
            //   seeks, dramatically speeding up mid-movie jumps.
            // - reconnect*: auto-recover transient drops on weak Wi-Fi.
            // - rw_timeout: 15s socket read/write timeout (microseconds) so dead
            //   sockets recover instead of hanging forever.
            options.formatContextOptions["probesize"] = 1_000_000
            options.formatContextOptions["analyzeduration"] = 1_000_000
            options.formatContextOptions["multiple_requests"] = 1
            options.formatContextOptions["reconnect"] = 1
            options.formatContextOptions["reconnect_streamed"] = 1
            options.formatContextOptions["reconnect_on_network_error"] = 1
            options.formatContextOptions["reconnect_delay_max"] = 5
            // Vesper: the local engine may wait a long time for a season
            // pack's first piece before sending body bytes, so loopback must
            // not time out the read; its lifetime is bounded by stop()'s
            // interrupt callback instead. Remote URLs keep the 15s timeout.
            if !Self.isLoopbackURL(url) {
                options.formatContextOptions["rw_timeout"] = 15_000_000
            }

            if !headers.isEmpty {
                options.appendHeader(headers)
            }
            return options
        }

        static func isLoopbackURL(_ url: URL) -> Bool {
            let host = url.host?
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                .lowercased()
            return host == "127.0.0.1" || host == "localhost" || host == "::1"
        }

        private func reportBufferedTime(from layer: KSPlayerLayer) {
            let cached = layer.player.playableTime
            guard cached.isFinite, cached > 0 else { return }
            controller?.updateBufferedTime(cached)
        }

        /// The cache of an online video outlives a reload of the same address,
        /// such as after the connection dropped.
        /// The torrent engine keeps its own files, so it is left out.
        func streamCache(for url: URL) -> StreamBlockCache? {
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  !Self.isLoopbackURL(url) else {
                streamCache = nil
                return nil
            }
            if let streamCache, streamCache.url == url { return streamCache }
            streamCache = nil
            let directory = FileManager.default.temporaryDirectory
            guard let free = DirectDownloadRules.availableDiskBytes(at: directory),
                  let capacity = StreamCacheBudget.capacity(freeBytes: free) else { return nil }
            streamCache = StreamBlockCache(url: url, directory: directory, capacity: capacity)
            return streamCache
        }

        private func reportCachedTimes() {
            guard let streamCache else { return }
            controller?.updateStreamCachedTimes(streamCache.cachedTimes)
        }

        /// KSPlayerLayer stops its delegate timer while paused even though
        /// MEPlayerItem keeps filling its buffer; report progress ourselves.
        private func startBufferReportTimer() {
            stopBufferReportTimer()
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self, let layer = self.playerLayer else { return }
                self.reportBufferedTime(from: layer)
                self.reportCachedTimes()
            }
            RunLoop.main.add(timer, forMode: .common)
            bufferReportTimer = timer
        }

        private func stopBufferReportTimer() {
            bufferReportTimer?.invalidate()
            bufferReportTimer = nil
        }

        private func applyMemoryBudget(to layer: KSPlayerLayer) {
            let duration = layer.player.duration
            let fileSize = knownFileSizeBytes > 0 ? knownFileSizeBytes : layer.player.fileSize
            let budget = PlayerBufferBudget.maxBufferDuration(
                fileSize: fileSize,
                duration: duration,
                availableMemoryBytes: PlayerBufferBudget.availableMemoryBytes()
            )
            if abs(layer.options.maxBufferDuration - budget) > 0.001 {
                layer.options.maxBufferDuration = budget
            }
        }

        // MARK: - PlayerEngine

        public func load(url: URL, headers: [String: String], startTime: TimeInterval) {
            cleanupPlayer()

            Self.configureGlobalOptions()
            let options = Self.makePlaybackOptions(
                url: url,
                startTime: startTime,
                headers: headers
            )
            options.streamCache = streamCache(for: url)

            storedCurrentTime = max(0, startTime)
            storedDuration = 0
            lastKnownPlaying = false
            pausedByViewer = false

            let layer = KSPlayerLayer(
                url: url,
                isAutoPlay: true,
                options: options,
                delegate: self
            )
            playerLayer = layer
            startBufferReportTimer()
            layer.player.playbackRate = Float(playbackRate)
            layer.player.playbackVolume = Float(volume)
            layer.player.isMuted = isMuted
            applyAspectMode(currentAspectMode, to: layer)
            if let container = containerView {
                attach(container: container)
            }
        }

        public func play() {
            lastKnownPlaying = true
            pausedByViewer = false
            playerLayer?.play()
        }

        public func pause() {
            lastKnownPlaying = false
            pausedByViewer = true
            playerLayer?.pause()
        }

        public func setExpectedFileSize(_ byteCount: Int64) {
            knownFileSizeBytes = byteCount > 0 ? Double(byteCount) : 0
        }

        public func seek(to time: TimeInterval) {
            seek(to: time) { _ in }
        }

        public func seek(to time: TimeInterval, completion: @escaping (Bool) -> Void) {
            let target = max(0, time)
            storedCurrentTime = target
            guard let layer = playerLayer else {
                completion(false)
                return
            }
            cancelSubtitleRefresh()
            embeddedSubtitleFeed.reset()
            if let id = selectedEmbeddedSubtitleID {
                controller?.updateEmbeddedSubtitle(.empty, trackID: id)
            }
            seekGeneration &+= 1
            let generation = seekGeneration
            guard layer.player.isReadyToPlay else {
                // KSPlayer keeps the target and applies it once the stream
                // opens, so this is accepted rather than failed. It must also
                // keep autoplay on, or playback would never start.
                layer.seek(time: target, autoPlay: !pausedByViewer) { _ in }
                completion(true)
                return
            }
            let shouldAutoPlay = lastKnownPlaying || layer.state.isPlaying
            layer.seek(time: target, autoPlay: shouldAutoPlay) { [weak self, weak layer] finished in
                Task { @MainActor [weak self] in
                    guard let self else {
                        completion(finished)
                        return
                    }
                    let isCurrent = self.seekGeneration == generation
                        && (layer == nil || self.playerLayer === layer)
                    if isCurrent {
                        if self.pausedByViewer, let layer, layer.state.isPlaying {
                            layer.pause()
                        }
                        self.controller?.handleEngineSeekFinished(
                            target: target,
                            succeeded: finished
                        )
                        self.scheduleSubtitleRefresh()
                    }
                    completion(finished)
                }
            }
            scheduleSubtitleRefresh()
        }

        public func setAspectMode(_ mode: PlayerAspectMode) {
            currentAspectMode = mode
            if let layer = playerLayer {
                applyAspectMode(mode, to: layer)
            }
        }

        public func selectAudioTrack(_ track: PlayerTrack) {
            guard let mediaTrack = audioTrackMap[track.id] else { return }
            playerLayer?.player.select(track: mediaTrack)
        }

        public func selectSubtitleTrack(_ track: PlayerTrack?) {
            cancelSubtitleRefresh()
            embeddedSubtitleFeed.reset()
            guard let layer = playerLayer else {
                selectedEmbeddedSubtitleID = nil
                selectedEmbeddedSubtitleInfo = nil
                return
            }
            // Text subtitle tracks are always decoded by KSPlayer; image tracks
            // must be enabled explicitly or they are discarded.
            for mediaTrack in layer.player.tracks(mediaType: .subtitle) where mediaTrack.isImageSubtitle {
                mediaTrack.isEnabled = false
            }
            guard let track, let mediaTrack = subtitleTrackMap[track.id] else {
                selectedEmbeddedSubtitleID = nil
                selectedEmbeddedSubtitleInfo = nil
                return
            }
            selectedEmbeddedSubtitleID = track.id
            selectedEmbeddedSubtitleInfo = subtitleInfoMap[track.id]
            if mediaTrack.isImageSubtitle {
                layer.player.select(track: mediaTrack)
            }
            controller?.updateEmbeddedSubtitle(.empty, trackID: track.id)
            scheduleSubtitleRefresh()
        }

        public func refreshEmbeddedSubtitle() {
            refreshEmbeddedSubtitleNow()
        }

        private func refreshEmbeddedSubtitleNow(
            at explicitTime: TimeInterval? = nil,
            detectBackwardSeek: Bool = false
        ) {
            guard let info = selectedEmbeddedSubtitleInfo,
                  let trackID = selectedEmbeddedSubtitleID else { return }
            let time = explicitTime ?? controller?.currentTime ?? currentTime
            let delay = controller?.subtitleStyle.delaySeconds ?? 0
            let referenceSize = playerLayer?.player.naturalSize ?? .zero
            let display = embeddedSubtitleFeed.update(
                search: { queryTime in
                    self.convertedSubtitleParts(
                        from: info.search(for: queryTime),
                        referenceSize: referenceSize
                    )
                },
                at: time,
                delay: delay,
                detectBackwardSeek: detectBackwardSeek
            )
            controller?.updateEmbeddedSubtitle(display, trackID: trackID)
        }

        private func convertedSubtitleParts(
            from parts: [SubtitlePart],
            referenceSize: CGSize
        ) -> [EmbeddedSubtitlePart] {
            parts.map { part in
                EmbeddedSubtitlePart(
                    start: part.start,
                    end: part.end,
                    rawText: part.text?.string,
                    image: part.image,
                    origin: part.origin,
                    referenceSize: referenceSize
                )
            }
        }

        /// Refreshes a handful of times after a seek or track change so
        /// subtitle frames decoded just afterwards show up even while paused.
        private func scheduleSubtitleRefresh() {
            guard selectedEmbeddedSubtitleInfo != nil else { return }
            cancelSubtitleRefresh()
            subtitleRefreshGeneration += 1
            let generation = subtitleRefreshGeneration
            subtitleRefreshTask = Task { [weak self] in
                let offsets: [TimeInterval] = [0, 0.12, 0.28, 0.6, 1.1, 1.8]
                var elapsed: UInt64 = 0
                for offset in offsets {
                    let nanos = UInt64(offset * 1_000_000_000)
                    if nanos > elapsed {
                        try? await Task.sleep(nanoseconds: nanos - elapsed)
                    }
                    if Task.isCancelled { return }
                    guard let self, self.subtitleRefreshGeneration == generation else { return }
                    elapsed = nanos
                    self.refreshEmbeddedSubtitleNow()
                }
            }
        }

        private func cancelSubtitleRefresh() {
            subtitleRefreshTask?.cancel()
            subtitleRefreshTask = nil
            subtitleRefreshGeneration += 1
        }

        public func setPictureInPictureEnabled(_ enabled: Bool) {
            guard let layer = playerLayer else { return }
            layer.isPipActive = enabled
        }

        public func stop() {
            cleanupPlayer()
            lastKnownPlaying = false
        }

        private func applyAspectMode(_ mode: PlayerAspectMode, to layer: KSPlayerLayer) {
            let contentMode: UIViewContentMode = mode == .fit ? .scaleAspectFit : .scaleAspectFill
            layer.player.contentMode = contentMode
            layer.player.view?.contentMode = contentMode
            layer.player.view?.setNeedsLayout()
        }

        private func cleanupPlayer() {
            cancelSubtitleRefresh()
            stopBufferReportTimer()
            seekGeneration &+= 1
            embeddedSubtitleFeed.reset()
            selectedEmbeddedSubtitleID = nil
            selectedEmbeddedSubtitleInfo = nil
            subtitleInfoMap.removeAll()
            guard let layer = playerLayer else { return }
            layer.delegate = nil
            layer.pause()
            layer.player.view?.removeFromSuperview()
            layer.stop()
            playerLayer = nil
            audioTrackMap.removeAll()
            subtitleTrackMap.removeAll()
        }

        // MARK: - Track enumeration

        private func enumerateTracks(from layer: KSPlayerLayer) {
            let audioMediaTracks = layer.player.tracks(mediaType: .audio)
            var audioTracks: [PlayerTrack] = []
            audioTrackMap.removeAll()
            for (index, mediaTrack) in audioMediaTracks.enumerated() {
                let id = "embedded:audio:\(mediaTrack.trackID)"
                let language = mediaTrack.languageCode?.isEmpty == false
                    ? mediaTrack.languageCode
                    : mediaTrack.language
                let rawName = mediaTrack.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = rawName.isEmpty
                    ? (language ?? "Audio \(index + 1)")
                    : rawName
                let track = PlayerTrack(
                    id: id,
                    name: name,
                    language: language,
                    isEmbedded: true,
                    externalURL: nil
                )
                audioTrackMap[id] = mediaTrack
                audioTracks.append(track)
            }

            let subtitleMediaTracks = layer.player.tracks(mediaType: .subtitle)
            var subtitleTracks: [PlayerTrack] = []
            subtitleTrackMap.removeAll()
            subtitleInfoMap.removeAll()
            for (index, mediaTrack) in subtitleMediaTracks.enumerated() {
                let id = "embedded:subtitle:\(mediaTrack.trackID)"
                let language = mediaTrack.languageCode?.isEmpty == false
                    ? mediaTrack.languageCode
                    : mediaTrack.language
                let rawName = mediaTrack.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = rawName.isEmpty
                    ? (language ?? "Subtitle \(index + 1)")
                    : rawName
                let track = PlayerTrack(
                    id: id,
                    name: name,
                    language: language,
                    isEmbedded: true,
                    externalURL: nil,
                    isImage: mediaTrack.isImageSubtitle,
                    isForced: SubtitleTrackMatcher.isForced(name: name),
                    isHearingImpaired: SubtitleTrackMatcher.isHearingImpaired(name: name)
                )
                subtitleTrackMap[id] = mediaTrack
                if let info = mediaTrack as? any SubtitleInfo {
                    subtitleInfoMap[id] = info
                }
                subtitleTracks.append(track)
            }

            controller?.updateEngineTracks(audio: audioTracks, subtitle: subtitleTracks)
        }

        // MARK: - KSPlayerLayerDelegate

        public func player(layer: KSPlayerLayer, state: KSPlayerState) {
            guard layer === playerLayer else { return }
            reportBufferedTime(from: layer)
            switch state {
            case .readyToPlay:
                storedCurrentTime = layer.player.currentPlaybackTime
                storedDuration = layer.player.duration
                applyMemoryBudget(to: layer)
                enumerateTracks(from: layer)
                let duration = layer.player.duration
                controller?.handleEngineReady(duration: duration)
                let chapters = layer.player.chapters.map {
                    PlayerChapter(startTime: $0.start, endTime: $0.end, title: $0.title)
                }
                if !chapters.isEmpty {
                    Task { [weak controller] in
                        await controller?.ingestChapters(chapters)
                    }
                }
            case .buffering:
                controller?.handleEngineState(isPlaying: lastKnownPlaying, isBuffering: true)
            case .bufferFinished:
                lastKnownPlaying = true
                controller?.handleEngineState(isPlaying: true, isBuffering: false)
            case .paused:
                lastKnownPlaying = false
                controller?.handleEngineState(isPlaying: false, isBuffering: false)
            case .playedToTheEnd:
                lastKnownPlaying = false
                controller?.handleEngineState(isPlaying: false, isBuffering: false)
                Task { [weak controller] in
                    await controller?.handlePlaybackEnded()
                }
            case .error:
                // `KSPlayerLayer` always follows `.error` with `finish(error:)`
                // in the same turn, which reports the detailed error message.
                lastKnownPlaying = false
                controller?.handleEngineState(isPlaying: false, isBuffering: false)
            case .initialized, .preparing:
                break
            }
        }

        public func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
            guard layer === playerLayer else { return }
            storedCurrentTime = currentTime
            if totalTime > 0 {
                storedDuration = totalTime
            }
            controller?.updatePlaybackTime(currentTime, duration: totalTime > 0 ? totalTime : nil)
            // Only subtitles have to follow the picture closely.
            let hasSubtitles = selectedEmbeddedSubtitleID != nil
                || controller?.subtitleCues.isEmpty == false
            layer.tickInterval = hasSubtitles ? 0.1 : 0.25
            refreshEmbeddedSubtitleNow(at: currentTime, detectBackwardSeek: true)
            reportBufferedTime(from: layer)
        }

        public func player(layer: KSPlayerLayer, finish error: Error?) {
            guard layer === playerLayer else { return }
            if let error {
                controller?.handlePlaybackError(error)
            }
        }

        public func player(layer: KSPlayerLayer, bufferedCount: Int, consumeTime: TimeInterval) {
            reportBufferedTime(from: layer)
        }
    }
}

private final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass {
        CALayer.self
    }
}
