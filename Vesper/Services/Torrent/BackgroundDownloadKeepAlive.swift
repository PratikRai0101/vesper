import AVFoundation
import Foundation
import Observation

/// Abstraction over the silent audio playback used to keep the process alive
/// while Downloads are active in the background (ADR-0005).
@MainActor
public protocol SilentAudioDriver: AnyObject {
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

public enum SilentAudioDriverError: Error, LocalizedError, Equatable, Sendable {
    case audioFormatUnavailable

    public var errorDescription: String? {
        switch self {
        case .audioFormatUnavailable:
            return "Could not create a silent PCM audio format."
        }
    }
}

/// Production driver that loops a zeroed PCM buffer through `AVAudioEngine`
/// with a `.playback` + `.mixWithOthers` session so background Downloads keep
/// their network sockets alive without interrupting other audio.
@MainActor
public final class AVAudioSilentDriver: SilentAudioDriver {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configurationObserver: NSObjectProtocol?

    public private(set) var isRunning = false

    public init() {}

    public func start() throws {
        guard !isRunning else { return }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
            throw SilentAudioDriverError.audioFormatUnavailable
        }
        buffer.frameLength = 44_100
        if let channel = buffer.floatChannelData?[0] {
            for index in 0..<Int(buffer.frameLength) {
                channel[index] = 0
            }
        }

        let audioEngine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        audioEngine.attach(playerNode)
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
        audioEngine.mainMixerNode.outputVolume = 0
        playerNode.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
        audioEngine.prepare()
        try audioEngine.start()
        playerNode.play()

        self.engine = audioEngine
        self.player = playerNode
        self.isRunning = true
        // Plugging in headphones and the like stops the engine by itself.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.restartEngine() }
        }
    }

    private func restartEngine() {
        guard isRunning, let engine, !engine.isRunning else { return }
        try? engine.start()
        player?.play()
    }

    public func stop() {
        guard isRunning else { return }
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: [.notifyOthersOnDeactivation]
        )
    }
}

/// Coordinates the opt-out silent audio keep-alive. Activates only when the
/// Download queue has active transfers, the feature is enabled, and video
/// playback has not suspended it.
@MainActor
@Observable
public final class BackgroundDownloadKeepAlive {
    @ObservationIgnored private let driver: SilentAudioDriver

    public var hasActiveDownloads: Bool = false {
        didSet {
            guard hasActiveDownloads != oldValue else { return }
            reconcile()
        }
    }

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            reconcile()
        }
    }

    public private(set) var isSuspendedForVideoPlayback: Bool = false
    public private(set) var isActive: Bool = false {
        didSet {
            if isActive != oldValue { onActiveChange?() }
        }
    }
    /// A phone call or Siri has taken the audio, and with it the reason for
    /// iPadOS to keep Vesper running.
    @ObservationIgnored private var isInterrupted = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored var onActiveChange: (@MainActor () -> Void)?
    public private(set) var lastErrorMessage: String?

    // Do not remove @inline(never). Swift 6.4.4's optimizer miscompiles inlined
    // @Observable initializers in Release builds: ObservationRegistrar is a
    // resilient type, so each @Observable class's `_$observationRegistrar` field
    // offset is computed at runtime when the class metadata is first initialized.
    // When an init is inlined into a caller, the optimizer can load that field
    // offset before calling the type metadata accessor, reading 0 and writing the
    // registrar over the object's isa pointer while the real slot stays nil. In the
    // shipped binary this crashed every Play with EXC_BAD_ACCESS at 0x10 in
    // ObservationRegistrar.willSet (via BackgroundDownloadKeepAlive's
    // isSuspendedForVideoPlayback setter in PlayerController.start()) because this
    // init was inlined through AppContainer.init into VesperApp.init.
    // scripts/check-observable-inits.py enforces this in Release builds.
    @inline(never)
    public init(
        driver: SilentAudioDriver? = nil,
        isEnabled: Bool = true
    ) {
        self.driver = driver ?? AVAudioSilentDriver()
        self.isEnabled = isEnabled
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            MainActor.assumeIsolated {
                if type == .began {
                    self?.audioWasInterrupted()
                } else {
                    self?.recoverFromInterruption()
                }
            }
        }
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    func audioWasInterrupted() {
        guard isActive else { return }
        isInterrupted = true
        reconcile()
    }

    /// The interruption is over, or Vesper is back on screen.
    func recoverFromInterruption() {
        isInterrupted = false
        reconcile()
    }

    public var shouldBeActive: Bool {
        hasActiveDownloads && isEnabled && !isSuspendedForVideoPlayback && !isInterrupted
    }

    /// Temporarily yields the audio session to video/PiP playback.
    public func suspendForVideoPlayback() {
        guard !isSuspendedForVideoPlayback else { return }
        isSuspendedForVideoPlayback = true
        reconcile()
    }

    /// Re-claims the keep-alive after video/PiP playback finishes, if the queue
    /// still has active Downloads and keep-alive is enabled.
    public func resumeAfterVideoPlayback() {
        guard isSuspendedForVideoPlayback else { return }
        isSuspendedForVideoPlayback = false
        reconcile()
    }

    private func reconcile() {
        if shouldBeActive {
            guard !isActive else { return }
            do {
                try driver.start()
                isActive = true
                lastErrorMessage = nil
            } catch {
                isActive = false
                lastErrorMessage = error.localizedDescription
            }
        } else {
            guard isActive || driver.isRunning else { return }
            driver.stop()
            isActive = false
        }
    }
}
