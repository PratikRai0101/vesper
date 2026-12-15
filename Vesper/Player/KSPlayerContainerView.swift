import AVFoundation
import AVKit
import KSPlayer
import SwiftUI
import UIKit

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
        private var storedCurrentTime: TimeInterval = 0
        private var storedDuration: TimeInterval = 0
        private var lastKnownPlaying = false
        private var currentAspectMode: PlayerAspectMode = .fit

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
            KSOptions.isAccurateSeek = true
            KSOptions.hardwareDecode = true
            KSOptions.canStartPictureInPictureAutomaticallyFromInline = true
            KSOptions.firstPlayerType = KSMEPlayer.self
            KSOptions.secondPlayerType = nil
        }

        // MARK: - PlayerEngine

        public func load(url: URL, headers: [String: String], startTime: TimeInterval) {
            cleanupPlayer()

            Self.configureGlobalOptions()
            let options = KSOptions()
            // `.plane` selects the AVSampleBufferDisplayLayer rendering path so
            // native PiP and HDR/Dolby Vision stay in one pipeline.
            options.display = .plane
            options.hardwareDecode = true
            options.isSecondOpen = true
            options.isAccurateSeek = true
            options.canStartPictureInPictureAutomaticallyFromInline = true
            options.autoSelectEmbedSubtitle = true
            options.preferredForwardBufferDuration = 3.0
            options.startPlayTime = max(0, startTime)
            if !headers.isEmpty {
                options.appendHeader(headers)
            }

            storedCurrentTime = max(0, startTime)
            storedDuration = 0
            lastKnownPlaying = false

            let layer = KSPlayerLayer(
                url: url,
                isAutoPlay: true,
                options: options,
                delegate: self
            )
            playerLayer = layer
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
            playerLayer?.play()
        }

        public func pause() {
            lastKnownPlaying = false
            playerLayer?.pause()
        }

        public func seek(to time: TimeInterval) {
            let target = max(0, time)
            storedCurrentTime = target
            guard let layer = playerLayer else { return }
            let shouldAutoPlay = lastKnownPlaying || layer.state.isPlaying
            layer.seek(time: target, autoPlay: shouldAutoPlay) { _ in }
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
            guard let layer = playerLayer else { return }
            if let track, let mediaTrack = subtitleTrackMap[track.id] {
                layer.player.select(track: mediaTrack)
            } else if track == nil {
                for mediaTrack in layer.player.tracks(mediaType: .subtitle) where mediaTrack.isEnabled {
                    mediaTrack.isEnabled = false
                }
            }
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
                    externalURL: nil
                )
                subtitleTrackMap[id] = mediaTrack
                subtitleTracks.append(track)
            }

            controller?.updateEngineTracks(audio: audioTracks, subtitle: subtitleTracks)
        }

        // MARK: - KSPlayerLayerDelegate

        public func player(layer: KSPlayerLayer, state: KSPlayerState) {
            guard layer === playerLayer else { return }
            switch state {
            case .readyToPlay:
                storedCurrentTime = layer.player.currentPlaybackTime
                storedDuration = layer.player.duration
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
                lastKnownPlaying = false
                controller?.handleEngineState(isPlaying: false, isBuffering: false)
                controller?.handlePlaybackError("Playback failed.")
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
        }

        public func player(layer: KSPlayerLayer, finish error: Error?) {
            guard layer === playerLayer else { return }
            if let error {
                controller?.handlePlaybackError(error.localizedDescription)
            }
        }

        public func player(layer: KSPlayerLayer, bufferedCount: Int, consumeTime: TimeInterval) {
            // Buffering progress is surfaced through KSPlayerLayer states.
        }
    }
}

private final class PlayerSurfaceView: UIView {
    override class var layerClass: AnyClass {
        CALayer.self
    }
}
