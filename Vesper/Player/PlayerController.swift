import Foundation
import Observation

public enum PlayerAspectMode: String, Codable, Sendable, CaseIterable, Hashable {
    case fit
    case fill

    public var toggled: PlayerAspectMode {
        self == .fit ? .fill : .fit
    }
}

/// An embedded media chapter exposed by the playback engine.
public struct PlayerChapter: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var startTime: TimeInterval
    public var endTime: TimeInterval
    public var title: String

    public var id: String {
        let startMS = Int((startTime * 1000).rounded())
        let endMS = Int((endTime * 1000).rounded())
        return "\(startMS)-\(endMS):\(title)"
    }

    public init(startTime: TimeInterval, endTime: TimeInterval, title: String) {
        self.startTime = startTime
        self.endTime = endTime
        self.title = title
    }
}

/// Live P2P torrent metrics surfaced in the in-player torrent HUD.
public struct TorrentPlaybackStats: Sendable, Equatable {
    public var downloadSpeedBps: Int64
    public var uploadSpeedBps: Int64
    public var livePeers: Int
    public var seenPeers: Int
    /// Bytes buffered by the torrent engine as a 0...1 fraction.
    public var bufferedFraction: Double
    /// The engine is verifying data already on disk before it downloads.
    public var isCheckingFiles: Bool

    public var bufferedPercent: Int {
        Int((min(1, max(0, bufferedFraction)) * 100).rounded())
    }

    public init(
        downloadSpeedBps: Int64 = 0,
        uploadSpeedBps: Int64 = 0,
        livePeers: Int = 0,
        seenPeers: Int = 0,
        bufferedFraction: Double = 0,
        isCheckingFiles: Bool = false
    ) {
        self.downloadSpeedBps = downloadSpeedBps
        self.uploadSpeedBps = uploadSpeedBps
        self.livePeers = livePeers
        self.seenPeers = seenPeers
        self.bufferedFraction = min(1, max(0, bufferedFraction))
        self.isCheckingFiles = isCheckingFiles
    }

    public init(status: TorrentStatus) {
        let fraction: Double
        if status.totalBytes > 0 {
            fraction = Double(status.progressBytes) / Double(status.totalBytes)
        } else if status.finished {
            fraction = 1
        } else {
            fraction = 0
        }
        self.init(
            downloadSpeedBps: status.downloadSpeedBps,
            uploadSpeedBps: status.uploadSpeedBps,
            livePeers: status.livePeers,
            seenPeers: status.seenPeers,
            bufferedFraction: fraction,
            isCheckingFiles: status.state == "initializing"
        )
    }
}

public enum PlayerControllerError: Error, LocalizedError, Equatable, Sendable {
    case noPlaybackURL

    public var errorDescription: String? {
        switch self {
        case .noPlaybackURL:
            return "The Stream could not be prepared for playback."
        }
    }
}

/// Playback engine abstraction implemented by the KSPlayer container and by
/// deterministic test doubles.
@MainActor
public protocol PlayerEngine: AnyObject {
    var currentTime: TimeInterval { get }
    var duration: TimeInterval { get }
    var isPlaying: Bool { get }
    var playbackRate: Double { get set }
    var volume: Double { get set }
    var isMuted: Bool { get set }

    func load(url: URL, headers: [String: String], startTime: TimeInterval)
    func play()
    func pause()
    func seek(to time: TimeInterval)
    func seek(to time: TimeInterval, completion: @escaping (Bool) -> Void)
    func setExpectedFileSize(_ byteCount: Int64)
    func setAspectMode(_ mode: PlayerAspectMode)
    func selectAudioTrack(_ track: PlayerTrack)
    func selectSubtitleTrack(_ track: PlayerTrack?)
    func refreshEmbeddedSubtitle()
    func setPictureInPictureEnabled(_ enabled: Bool)
    func stop()
}

public extension PlayerEngine {
    func refreshEmbeddedSubtitle() {}
    func setExpectedFileSize(_ byteCount: Int64) {}

    func seek(to time: TimeInterval, completion: @escaping (Bool) -> Void) {
        seek(to: time)
    }
}

/// Orchestrates a complete playback session: Stream preparation, Watch
/// Progress, Skip Segments and Auto-Skip, external subtitles, torrent stats,
/// mid-playback Stream switching, and background keep-alive handoff.
@MainActor
@Observable
public final class PlayerController {
    // MARK: - Session identity

    public let title: Title
    public let episode: Episode?
    public let nextEpisode: Episode?

    @ObservationIgnored private let profileManager: ProfileManager
    @ObservationIgnored private let streamCacheManager: StreamCacheManager
    @ObservationIgnored private let downloadManager: DownloadManager?
    @ObservationIgnored private let backgroundKeepAlive: BackgroundDownloadKeepAlive
    @ObservationIgnored private let skipSegmentResolver: SkipSegmentResolver
    @ObservationIgnored private let stremioClient: StremioAddonClient
    @ObservationIgnored private let syncCoordinator: SyncCoordinator?
    @ObservationIgnored private let torrentEngine: TorrentEngineProtocol?
    @ObservationIgnored private let subtitleSession: URLSession
    @ObservationIgnored private let webPageLinks: WebPageLinks?
    @ObservationIgnored private let webPageCheckDelay: TimeInterval
    @ObservationIgnored private let startsFromBeginning: Bool
    @ObservationIgnored private let playbackLog: PlaybackLog?
    @ObservationIgnored private var lastLoadAt: Date?
    @ObservationIgnored private var lastLogWrite: Task<Void, Never>?
    @ObservationIgnored private let torrentPollInterval: TimeInterval
    @ObservationIgnored private let progressCheckpointInterval: TimeInterval
    @ObservationIgnored public let seekCoalesceInterval: TimeInterval
    @ObservationIgnored public let seekWatchdogDelay: TimeInterval
    @ObservationIgnored public let recoveryBackoffBase: TimeInterval
    @ObservationIgnored public let maxRecoveryAttempts: Int
    /// How long a waiting torrent may go without any sign of data.
    @ObservationIgnored public let torrentStallLimit: TimeInterval

    // MARK: - Observable playback state

    public private(set) var currentStream: RankedStream
    public private(set) var availableStreams: [RankedStream]
    public private(set) var playbackURL: URL?
    public private(set) var headers: [String: String] = [:]
    /// Changes with every tick of the engine. A view that reads it redraws
    /// just as often, so nothing should while the controls are hidden.
    public private(set) var currentTime: TimeInterval = 0 {
        didSet { updateFinalSeconds() }
    }
    public private(set) var duration: TimeInterval = 0 {
        didSet { updateFinalSeconds() }
    }
    private var isInFinalSeconds = false
    public private(set) var isPlaying: Bool = false
    public private(set) var isBuffering: Bool = false
    public private(set) var isStarted: Bool = false
    public private(set) var isClosed: Bool = false
    public private(set) var resumeTime: TimeInterval = 0
    /// Plain-language failure shown on the error card.
    public private(set) var errorMessage: String?
    /// Raw engine/technical detail kept as small secondary text under
    /// `errorMessage` for diagnosis.
    public private(set) var errorDetail: String?
    public private(set) var errorKind: PlaybackErrorKind?
    /// Streams that stopped or never started in this session.
    private var failedStreamKeys: Set<String> = []
    /// The video played to its last second.
    public private(set) var didReachEnd = false
    /// The last minute, or the end credits when they are known.
    public private(set) var isNearEnd = false

    // MARK: - Buffering, coalesced seek & recovery state

    /// Furthest timestamp currently cached/buffered ahead by the playback
    /// engine, clamped to `[currentTime, effectiveDuration]`.
    public private(set) var bufferedTime: TimeInterval = 0
    /// Non-nil while coalescing rapid relative seeks or waiting for an
    /// in-flight seek to finish, so the HUD can show "Seeking to …".
    public private(set) var pendingSeekTarget: TimeInterval?
    /// Visible cached bands as sorted, non-overlapping 0...1 fractions of
    /// `effectiveDuration`. Equatable so the scrubber only redraws on change.
    public private(set) var cachedBarRanges: [ClosedRange<Double>] = []
    /// True while a silent reconnect reload is in flight after a transient
    /// playback drop, so the HUD can show "Reconnecting…".
    public private(set) var isRecoveringFromDrop: Bool = false
    /// True while start, switch, or Try Again is preparing a Stream, before
    /// the engine has anything to load.
    public private(set) var isPreparingForViewer = false

    public private(set) var aspectMode: PlayerAspectMode = .fit
    public private(set) var playbackRate: Double = 1.0
    public private(set) var volume: Double = 1.0
    public private(set) var isMuted: Bool = false
    public private(set) var isPictureInPictureActive: Bool = false

    // MARK: - Skip Segments

    public private(set) var skipSegments: [SkipSegment] = []
    public private(set) var activeSkipSegment: SkipSegment?
    public private(set) var handledSkipSegmentIDs: Set<String> = []
    public private(set) var autoSkippedSegmentIDs: Set<String> = []
    public private(set) var chapters: [PlayerChapter] = []

    // MARK: - Subtitles & audio

    public var subtitleStyle: SubtitleStyle = SubtitleStyle()
    public private(set) var subtitleCues: [SubtitleCue] = []
    public private(set) var externalSubtitleTracks: [PlayerTrack] = []
    public private(set) var embeddedSubtitleTracks: [PlayerTrack] = []
    public private(set) var embeddedAudioTracks: [PlayerTrack] = []
    public private(set) var selectedSubtitleTrackID: String?
    public private(set) var selectedAudioTrackID: String?
    public private(set) var subtitleErrorMessage: String?
    public private(set) var embeddedSubtitleDisplay: EmbeddedSubtitleDisplay = .empty
    public private(set) var manualSubtitleChoice: SubtitleChoice?

    // MARK: - P2P torrent state

    public private(set) var torrentStats: TorrentPlaybackStats?
    public private(set) var activeTorrentID: Int?
    public private(set) var activeTorrentInfoHash: String?

    // MARK: - Internal state

    @ObservationIgnored private weak var engine: (any PlayerEngine)?
    @ObservationIgnored private var profileID: UUID?
    @ObservationIgnored private var activeTorrent: PreparedTorrentStream?
    @ObservationIgnored private var torrentPollTask: Task<Void, Never>?
    @ObservationIgnored private var torrentCachedRanges: [ClosedRange<Double>] = []
    /// Parts of an online video that are still on disk, in seconds.
    @ObservationIgnored private var lastRelativeSeekAt = Date.distantPast
    @ObservationIgnored private var streamCachedTimes: [ClosedRange<TimeInterval>] = []
    @ObservationIgnored private var seekWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var seekGeneration: UInt64 = 0
    @ObservationIgnored private var seekRecoveryAttempted = false
    @ObservationIgnored private var seekStartedAt = Date()
    @ObservationIgnored private var seekTorrentProgressObserved = false
    @ObservationIgnored private var lastTorrentProgressBytes: Int64?
    @ObservationIgnored private var torrentStallSeconds: TimeInterval = 0
    @ObservationIgnored private var lastStallCheck: Date?
    @ObservationIgnored private var lastTorrentStatus: TorrentStatus?
    @ObservationIgnored private var lastCheckpointTime: TimeInterval = 0
    @ObservationIgnored private var pendingRelativeSeekTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryAttempts = 0
    @ObservationIgnored private var webPageCheck: Task<Void, Never>?
    /// The error card says the link is a web page; later engine callbacks for
    /// the same load must not replace it or reconnect.
    @ObservationIgnored private var stoppedAtWebPage = false
    /// Bumped whenever a new prepare starts or the session closes/switches so
    /// an in-flight re-prepare never installs stale playback.
    @ObservationIgnored private var playbackGeneration: UInt64 = 0
    /// The viewer asked for a pause, so a reload must not start playing.
    @ObservationIgnored private var pausedByViewer = false
    /// The current Stream has shown video at least once since it was chosen.
    private var hasPlayedCurrentStream = false
    /// Set when a paused session reloads, so the engine redraws its frame.
    @ObservationIgnored private var redrawsPausedFrameWhenReady = false
    /// Stream whose Skip Segments and external subtitles have been looked up.
    @ObservationIgnored private var extrasStreamID: String?
    @ObservationIgnored private var didResolveSkipSegments = false
    @ObservationIgnored private let deviceLanguages: [String]
    @ObservationIgnored private var subtitleSelectionResolved = false
    @ObservationIgnored private var hasEnumeratedEmbeddedTracks = false
    /// Set when the engine reloads the same Stream and forgets its tracks.
    @ObservationIgnored private var needsTrackReselection = false
    @ObservationIgnored private static let seekArrivalTolerance: TimeInterval = 2.5
    @ObservationIgnored internal var pendingProgressSaveTask: Task<Void, Never>?
    @ObservationIgnored internal var pendingScrobbleTask: Task<Void, Never>?

    // MARK: - Init

    // @inline(never): see BackgroundDownloadKeepAlive.init for why.
    @inline(never)
    init(
        title: Title,
        episode: Episode? = nil,
        nextEpisode: Episode? = nil,
        initialStream: RankedStream,
        availableStreams: [RankedStream] = [],
        profileManager: ProfileManager,
        streamCacheManager: StreamCacheManager,
        downloadManager: DownloadManager? = nil,
        backgroundKeepAlive: BackgroundDownloadKeepAlive,
        skipSegmentResolver: SkipSegmentResolver = SkipSegmentResolver(),
        stremioClient: StremioAddonClient = StremioAddonClient(),
        syncCoordinator: SyncCoordinator? = nil,
        torrentEngine: TorrentEngineProtocol? = nil,
        subtitleSession: URLSession = .shared,
        torrentPollInterval: TimeInterval = 1.0,
        progressCheckpointInterval: TimeInterval = 10.0,
        seekCoalesceInterval: TimeInterval = 0.22,
        seekWatchdogDelay: TimeInterval = 8.0,
        recoveryBackoffBase: TimeInterval = 1.0,
        maxRecoveryAttempts: Int = 2,
        torrentStallLimit: TimeInterval = 90,
        webPageLinks: WebPageLinks? = nil,
        webPageCheckDelay: TimeInterval = 4,
        playbackLog: PlaybackLog? = nil,
        deviceLanguages: [String] = Locale.preferredLanguages,
        initialSubtitleChoice: SubtitleChoice? = nil,
        startsFromBeginning: Bool = false
    ) {
        self.title = title
        self.episode = episode
        self.nextEpisode = nextEpisode
        self.currentStream = initialStream
        var streams = availableStreams
        if !streams.contains(where: { $0.stream.id == initialStream.stream.id }) {
            streams.insert(initialStream, at: 0)
        }
        self.availableStreams = streams
        self.profileManager = profileManager
        self.streamCacheManager = streamCacheManager
        self.downloadManager = downloadManager
        self.backgroundKeepAlive = backgroundKeepAlive
        self.skipSegmentResolver = skipSegmentResolver
        self.stremioClient = stremioClient
        self.syncCoordinator = syncCoordinator
        self.torrentEngine = torrentEngine
        self.subtitleSession = subtitleSession
        self.webPageLinks = webPageLinks
        self.webPageCheckDelay = max(0, webPageCheckDelay)
        self.playbackLog = playbackLog
        self.torrentPollInterval = max(0.005, torrentPollInterval)
        self.progressCheckpointInterval = max(0.1, progressCheckpointInterval)
        self.seekCoalesceInterval = max(0, seekCoalesceInterval)
        self.seekWatchdogDelay = max(0.001, seekWatchdogDelay)
        self.recoveryBackoffBase = max(0, recoveryBackoffBase)
        self.maxRecoveryAttempts = max(0, maxRecoveryAttempts)
        self.torrentStallLimit = max(0.001, torrentStallLimit)
        self.deviceLanguages = deviceLanguages
        self.manualSubtitleChoice = initialSubtitleChoice
        self.startsFromBeginning = startsFromBeginning
    }

    // MARK: - Derived state

    public var watchTarget: WatchTarget {
        if let episode {
            return .episode(
                titleID: title.id,
                seasonNumber: episode.seasonNumber,
                episodeNumber: episode.episodeNumber
            )
        }
        return .title(titleID: title.id)
    }

    public var effectiveDuration: TimeInterval {
        if duration > 0 { return duration }
        return estimatedDuration
    }

    /// Seconds of video cached ahead of the current playback position: the
    /// furthest of KSPlayer's RAM buffer and the on-disk torrent band that
    /// contains the playhead.
    public var cachedAheadSeconds: TimeInterval {
        var furthest = bufferedTime
        if isStreamingTorrent, effectiveDuration > 0 {
            let playheadFraction = currentTime / effectiveDuration
            if let band = torrentCachedRanges.first(where: {
                $0.lowerBound <= playheadFraction + 0.000_001
                    && playheadFraction <= $0.upperBound + 0.000_001
            }) {
                furthest = max(furthest, band.upperBound * effectiveDuration)
            }
        } else if let band = streamCachedTimes.first(where: { $0.contains(currentTime) }) {
            furthest = max(furthest, band.upperBound)
        }
        return max(0, furthest - currentTime)
    }

    private static func sanitizedFractionRanges(
        _ ranges: [ClosedRange<Double>]
    ) -> [ClosedRange<Double>] {
        let clamped = ranges.compactMap { range -> ClosedRange<Double>? in
            let lower = min(1, max(0, min(range.lowerBound, range.upperBound)))
            let upper = min(1, max(0, max(range.lowerBound, range.upperBound)))
            guard upper > lower else { return nil }
            return lower...upper
        }.sorted { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound { return lhs.lowerBound < rhs.lowerBound }
            return lhs.upperBound < rhs.upperBound
        }
        var merged: [ClosedRange<Double>] = []
        for range in clamped {
            if let last = merged.last, range.lowerBound <= last.upperBound + 0.000_001 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private func recomputeCachedBarRanges() {
        let total = effectiveDuration
        var bands: [ClosedRange<Double>] = []
        if isStreamingTorrent {
            bands = torrentCachedRanges
            if total > 0, bufferedTime > currentTime {
                bands.append((currentTime / total)...(bufferedTime / total))
            }
        } else if total > 0 {
            bands = streamCachedTimes.map { ($0.lowerBound / total)...($0.upperBound / total) }
            if bufferedTime > currentTime {
                bands.append((currentTime / total)...(bufferedTime / total))
            }
        }
        let next = Self.sanitizedFractionRanges(bands)
        if cachedBarRanges != next {
            cachedBarRanges = next
        }
    }

    /// Cached/buffered far edge as a 0...1 fraction of `effectiveDuration`.
    public var bufferedTimeFraction: Double {
        let total = effectiveDuration
        guard total > 0 else { return 0 }
        return min(1, max(0, bufferedTime / total))
    }

    public var estimatedDuration: TimeInterval {
        if let minutes = episode?.runtimeMinutes, minutes > 0 {
            return Double(minutes) * 60
        }
        if let minutes = title.runtimeMinutes, minutes > 0 {
            return Double(minutes) * 60
        }
        return 0
    }

    public var audioTracks: [PlayerTrack] {
        embeddedAudioTracks
    }

    public var subtitleTracks: [PlayerTrack] {
        embeddedSubtitleTracks + externalSubtitleTracks
    }

    public var activeSubtitleText: String {
        guard !subtitleCues.isEmpty else { return "" }
        return SubtitleParser.activeText(
            in: subtitleCues,
            at: currentTime,
            delaySeconds: subtitleStyle.delaySeconds
        ) ?? ""
    }

    public var isStreamingTorrent: Bool {
        currentStream.stream.isTorrent && activeTorrentID != nil
    }

    /// What a torrent Stream is waiting for before its first frame, or nil
    /// once it has played or when the Stream isn't a torrent.
    public var torrentWaitDescription: String? {
        guard currentStream.stream.isTorrent, !hasPlayedCurrentStream, !isClosed else { return nil }
        guard let stats = torrentStats, activeTorrentID != nil else {
            return isPreparingForViewer || activeTorrentID != nil
                ? "Finding people sharing this video…"
                : nil
        }
        if stats.isCheckingFiles { return "Checking saved data…" }
        if stats.bufferedFraction >= 1 { return "Opening the video…" }
        if stats.downloadSpeedBps > 0 {
            let speed = ByteCountFormatter.string(
                fromByteCount: stats.downloadSpeedBps,
                countStyle: .file
            )
            return "Downloading the first part… · \(speed)/s"
        }
        guard stats.livePeers > 0 else { return "Finding people sharing this video…" }
        let people = stats.livePeers == 1 ? "1 person" : "\(stats.livePeers) people"
        return "Connected to \(people), waiting for data…"
    }

    public var shouldShowNextEpisodePrompt: Bool {
        guard nextEpisode != nil, offersNextEpisode else { return false }
        if let activeSkipSegment, activeSkipSegment.kind == .outro {
            return true
        }
        return isInFinalSeconds
    }

    private func updateFinalSeconds() {
        let isFinal = duration > 0 && duration - currentTime <= 30
        if isInFinalSeconds != isFinal { isInFinalSeconds = isFinal }
    }

    private var offersNextEpisode: Bool {
        profileManager.activeProfile?.playbackPreferences.autoPlayNextEpisode ?? true
    }

    /// The current Stream has shown video since it was chosen.
    public var hasPlayedVideo: Bool { hasPlayedCurrentStream }

    /// The Stream "Try the next one" starts: the best one that can play and
    /// has not failed in this session.
    public var nextStreamToTry: RankedStream? {
        let currentKey = StreamRanker.deduplicationKey(for: currentStream.stream)
        let start = availableStreams.firstIndex {
            StreamRanker.deduplicationKey(for: $0.stream) == currentKey
        }.map { $0 + 1 } ?? 0
        let ordered = availableStreams[start...] + availableStreams[..<start]
        return ordered.first { ranked in
            let key = StreamRanker.deduplicationKey(for: ranked.stream)
            return key != currentKey
                && !failedStreamKeys.contains(key)
                && !ranked.opensWebPage
                && (ranked.isAllowed || ranked.isLocalDownload)
        }
    }

    public var nextEpisodeCountdown: TimeInterval {
        guard duration > 0 else { return 0 }
        return max(0, duration - currentTime)
    }

    public var episodeLabel: String? {
        guard let episode else { return nil }
        return "S\(episode.seasonNumber) · E\(episode.episodeNumber)"
    }

    public var streamHeaders: [String: String] {
        headers
    }

    // MARK: - Engine attachment

    /// Attaches the KSPlayer-backed engine. If playback has already started,
    /// the current Stream is loaded immediately at the current timestamp.
    public func attachEngine(_ engine: any PlayerEngine) {
        self.engine = engine
        engine.setAspectMode(aspectMode)
        engine.volume = volume
        engine.isMuted = isMuted
        engine.playbackRate = playbackRate
        if isStarted, !isClosed, let playbackURL {
            let startAt = currentTime > 0 ? currentTime : resumeTime
            cancelPendingRelativeSeek()
            cancelRecovery()
            recoveryAttempts = 0
            isRecoveringFromDrop = false
            currentTime = startAt
            bufferedTime = clampedTime(startAt)
            engine.setExpectedFileSize(activeTorrent?.fileSizeBytes ?? 0)
            recomputeCachedBarRanges()
            engine.load(url: playbackURL, headers: headers, startTime: startAt)
        }
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        isClosed = false
        playbackGeneration &+= 1
        let generation = playbackGeneration
        backgroundKeepAlive.suspendForVideoPlayback()

        if !profileManager.isBootstrapped {
            try? await profileManager.bootstrap()
        }
        profileID = profileManager.activeProfileID
        loadSavedResumePosition()
        // Closing saves the current time, also when the Stream never starts.
        currentTime = resumeTime

        duration = estimatedDuration
        guard await prepareAndInstall(currentStream, startAt: resumeTime, generation: generation) else {
            return
        }
        await loadExtras(for: currentStream)
    }

    /// Prepares `stream` on the viewer's behalf and loads it. Returns false if
    /// preparation failed or was superseded by a close, switch, or retry.
    private func prepareAndInstall(
        _ target: RankedStream,
        startAt: TimeInterval,
        generation: UInt64
    ) async -> Bool {
        isPreparingForViewer = true
        lastLoadAt = Date()
        lastTorrentStatus = nil
        log(.load)
        defer {
            if generation == playbackGeneration { isPreparingForViewer = false }
        }
        do {
            let prepared = try await preparePlayback(for: target)
            guard isCurrent(generation, streamID: target.stream.id) else {
                await discard(prepared)
                return false
            }
            installPreparedPlayback(prepared, startAt: startAt)
            return true
        } catch {
            guard isCurrent(generation, streamID: target.stream.id) else { return false }
            playbackURL = nil
            headers = [:]
            resetSubtitleStateForPlayback()
            presentPlaybackError(error)
            log(.error, PlaybackErrorMapper.presentation(for: error))
            isBuffering = false
            isPlaying = false
            bufferedTime = currentTime
            cachedBarRanges = []
            return false
        }
    }

    private func isCurrent(_ generation: UInt64, streamID: String) -> Bool {
        !isClosed && generation == playbackGeneration && currentStream.stream.id == streamID
    }

    /// Stops a torrent whose preparation finished after the session moved on.
    /// Leaves it alone when the session now plays that same torrent.
    private func discard(_ prepared: PreparedPlayback) async {
        guard let torrent = prepared.torrent else { return }
        if !isClosed, Self.infoHash(of: currentStream.stream) == torrent.infoHash.lowercased() {
            return
        }
        await streamCacheManager.stopStreamingSession(
            torrentID: torrent.torrentID,
            infoHash: torrent.infoHash
        )
    }

    private static func infoHash(of stream: Stream) -> String? {
        guard case .torrent(let magnet, let infoHash, _, _) = stream.source else { return nil }
        return StreamCacheManager.normalizedInfoHash(infoHash)
            ?? StreamCacheManager.infoHash(fromMagnet: magnet)
    }

    /// Looks up Skip Segments (once per session) and external subtitles (once
    /// per Stream). Runs after playback has been handed to the engine.
    private func loadExtras(for ranked: RankedStream) async {
        let streamID = ranked.stream.id
        guard extrasStreamID != streamID else { return }
        extrasStreamID = streamID

        let resolver = skipSegmentResolver
        let title = self.title
        let episode = self.episode
        let episodeLength = effectiveDuration > 0 ? effectiveDuration : nil
        let embedded = embeddedSkipCandidateSegments()
        let needsSegments = !didResolveSkipSegments
        let addons = profileManager.addons
        let stremio = stremioClient
        let contentType = title.kind == .movie ? "movie" : "series"
        let contentID = stremioContentID()
        let streamSubtitles = ranked.stream.subtitles
        async let resolvedSegments: [SkipSegment]? = needsSegments
            ? resolver.resolve(
                for: title,
                episode: episode,
                episodeLength: episodeLength,
                embeddedChapters: embedded
            )
            : nil
        async let externalTracks = Self.fetchExternalSubtitleTracks(
            client: stremio,
            addons: addons,
            type: contentType,
            id: contentID,
            streamSubtitles: streamSubtitles
        )

        let (segments, tracks) = await (resolvedSegments, externalTracks)
        guard !isClosed, currentStream.stream.id == streamID else { return }
        externalSubtitleTracks = tracks
        if hasEnumeratedEmbeddedTracks {
            applyPendingSubtitleSelection()
        }
        if let segments {
            didResolveSkipSegments = true
            applySkipSegments(segments)
        }
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        playbackGeneration &+= 1
        isPreparingForViewer = false
        log(.close)
        cancelWebPageCheck()
        cancelPendingRelativeSeek()
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        bufferedTime = 0
        torrentCachedRanges = []
        streamCachedTimes = []
        cachedBarRanges = []
        lastTorrentProgressBytes = nil
        seekRecoveryAttempted = false
        seekTorrentProgressObserved = false
        clearPlaybackError()
        engine?.setPictureInPictureEnabled(false)
        engine?.stop()
        isPlaying = false
        isBuffering = false
        stopTorrentStatsPolling()
        torrentStats = nil

        await stopActiveTorrentSession()
        let progress = await persistWatchProgress(
            isCompleted: didReachEnd ? true : nil
        )
        if let progress {
            triggerBackgroundScrobble(progress: progress)
        }
        backgroundKeepAlive.resumeAfterVideoPlayback()
    }

    /// The current Stream once it has really played, so one that never worked
    /// is not started again next time.
    var playedStream: RememberedStream? {
        guard hasPlayedCurrentStream else { return nil }
        return RememberedStream(
            stream: currentStream.stream,
            titleID: title.id,
            episodeID: episode?.id
        )
    }

    /// Fills the list of other Streams while a remembered one already plays.
    func offerStreams(_ ranked: [RankedStream]) {
        let currentKey = StreamRanker.deduplicationKey(for: currentStream.stream)
        var streams = ranked
        if let index = streams.firstIndex(where: {
            StreamRanker.deduplicationKey(for: $0.stream) == currentKey
        }) {
            streams[index] = currentStream
        } else {
            streams.insert(currentStream, at: 0)
        }
        availableStreams = streams
    }

    /// Stops the previous torrent and prepares the new Stream, preserving the
    /// exact playback timestamp.
    public func switchStream(to newStream: RankedStream) async {
        guard !isClosed else { return }
        guard newStream.stream.id != currentStream.stream.id else { return }

        cancelWebPageCheck()
        cancelPendingRelativeSeek()
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        playbackGeneration &+= 1
        let generation = playbackGeneration
        let resumeAt = max(currentTime, engine?.currentTime ?? 0)
        currentTime = resumeAt
        resumeTime = resumeAt
        bufferedTime = clampedTime(resumeAt)
        torrentCachedRanges = []
        streamCachedTimes = []
        cachedBarRanges = []
        lastTorrentProgressBytes = nil
        seekRecoveryAttempted = false
        seekTorrentProgressObserved = false

        engine?.pause()
        engine?.stop()
        resetSubtitleStateForPlayback()
        await stopActiveTorrentSession()
        stopTorrentStatsPolling()
        torrentStats = nil
        activeTorrent = nil
        activeTorrentID = nil
        activeTorrentInfoHash = nil

        currentStream = newStream
        if !availableStreams.contains(where: { $0.stream.id == newStream.stream.id }) {
            availableStreams.append(newStream)
        }

        pausedByViewer = false
        hasPlayedCurrentStream = false
        extrasStreamID = nil
        clearPlaybackError()
        guard await prepareAndInstall(newStream, startAt: resumeAt, generation: generation) else {
            return
        }
        await loadExtras(for: newStream)
        guard !isClosed, currentStream.stream.id == newStream.stream.id else { return }
        updateActiveSkipSegment()
        evaluateAutoSkipIfNeeded()
    }

    /// "Try the next one": carries on in another Stream at the same position.
    public func tryNextStream() async {
        guard let next = nextStreamToTry else { return }
        await switchStream(to: next)
    }

    /// Starts the finished video again from the beginning.
    public func watchAgain() {
        guard !isClosed else { return }
        play()
        seek(to: 0)
    }

    /// "Try Again": re-runs full Stream preparation for the current Stream and
    /// reloads the player at the position the viewer was at. Safe if the
    /// player closes or switches Streams while preparation is in flight.
    public func retryPlayback() async {
        guard !isClosed, isStarted else { return }
        let targetStream = currentStream
        let retryPosition = max(0, max(currentTime, engine?.currentTime ?? 0))

        playbackGeneration &+= 1
        let generation = playbackGeneration
        cancelWebPageCheck()
        cancelPendingRelativeSeek()
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        seekRecoveryAttempted = false
        seekTorrentProgressObserved = false
        lastTorrentProgressBytes = nil
        pausedByViewer = false
        extrasStreamID = nil
        isBuffering = true
        isPlaying = false
        bufferedTime = clampedTime(retryPosition)
        torrentCachedRanges = []
        streamCachedTimes = []
        cachedBarRanges = []
        clearPlaybackError()
        engine?.pause()
        engine?.stop()
        resetSubtitleStateForPlayback()
        stopTorrentStatsPolling()
        torrentStats = nil
        await stopActiveTorrentSession()

        guard await prepareAndInstall(
            targetStream,
            startAt: retryPosition,
            generation: generation
        ) else { return }
        await loadExtras(for: targetStream)
    }

    /// The engine restarted (its local server died while the app was
    /// suspended), so the open torrent's URL and ID are no longer valid.
    /// Prepares it again at the same position and keeps a pause paused.
    func handleTorrentEngineRestarted() {
        guard isStarted, !isClosed, activeTorrent != nil,
              recoveryTask == nil, !isPreparingForViewer else { return }
        log(.engineRestarted)
        let wasIdle = !isPlaying && !isBuffering && errorMessage == nil
        let staysPaused = pausedByViewer || wasIdle
        recoveryTask = Task { [weak self] in
            await self?.reprepareActiveTorrent(staysPaused: staysPaused)
        }
    }

    // MARK: - Playback controls

    public func play() {
        guard !isClosed else { return }
        pausedByViewer = false
        redrawsPausedFrameWhenReady = false
        engine?.play()
        isPlaying = true
        didReachEnd = false
    }

    public func pause() async {
        pausedByViewer = true
        engine?.pause()
        isPlaying = false
        await persistWatchProgress()
    }

    public func togglePlayPause() async {
        if isPlaying {
            await pause()
        } else {
            play()
        }
    }

    /// Immediate seek for scrubber release, Skip Segment jumps, and direct
    /// position changes. Cancels any queued coalesced relative seek.
    public func seek(to time: TimeInterval) {
        guard !isClosed else { return }
        let target = clampedTime(time)
        beginSeekRequest(to: target)
        if target < effectiveDuration {
            didReachEnd = false
        }
        updateActiveSkipSegment()
        if evaluateAutoSkipIfNeeded() {
            return
        }
        dispatchSeekForCurrentGeneration()
    }

    /// Relative seek (double-tap / remote / keyboard ±10s). Rapid taps within
    /// `seekCoalesceInterval` accumulate into `pendingSeekTarget` and dispatch
    /// a single `engine.seek(to:)`, preventing overlapping HTTP Range requests.
    /// Where nothing has to be fetched, the first tap jumps right away.
    public func seek(by delta: TimeInterval) {
        guard !isClosed else { return }
        let base = pendingSeekTarget ?? currentTime
        let target = clampedTime(base + delta)
        beginSeekRequest(to: target)
        if target < effectiveDuration {
            didReachEnd = false
        }
        updateActiveSkipSegment()
        if evaluateAutoSkipIfNeeded() {
            // Auto-Skip superseded the relative seek with an immediate jump.
            return
        }

        let interval = seekCoalesceInterval
        let isFirstTap = Date().timeIntervalSince(lastRelativeSeekAt) >= interval
        lastRelativeSeekAt = Date()
        guard interval > 0, !(isFirstTap && isOnDevice(target)) else {
            dispatchSeekForCurrentGeneration()
            return
        }
        pendingRelativeSeekTask = Task { [weak self] in
            let nanoseconds = UInt64(max(0.001, interval) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.flushPendingRelativeSeek()
        }
    }

    private func isOnDevice(_ time: TimeInterval) -> Bool {
        playbackURL?.isFileURL == true || streamCachedTimes.contains { $0.contains(time) }
    }

    private func flushPendingRelativeSeek() {
        pendingRelativeSeekTask = nil
        guard !isClosed, pendingSeekTarget != nil else { return }
        dispatchSeekForCurrentGeneration()
    }

    /// Starts a new seek request: invalidates older engine completions,
    /// immediately shows the target, and arms the watchdog.
    private func beginSeekRequest(to target: TimeInterval) {
        cancelPendingRelativeSeek()
        seekGeneration &+= 1
        seekRecoveryAttempted = false
        seekStartedAt = Date()
        seekTorrentProgressObserved = false
        pendingSeekTarget = target
        currentTime = target
        normalizeBufferedTime()
        recomputeCachedBarRanges()
        armSeekWatchdog(generation: seekGeneration)
    }

    private func beginImmediateSeek(to target: TimeInterval) {
        beginSeekRequest(to: target)
        if target < effectiveDuration {
            didReachEnd = false
        }
        dispatchSeekForCurrentGeneration()
    }

    private func dispatchSeekForCurrentGeneration() {
        guard !isClosed, let target = pendingSeekTarget else { return }
        let generation = seekGeneration
        guard let engine else {
            pendingSeekTarget = nil
            cancelSeekWatchdog()
            return
        }
        engine.seek(to: target) { [weak self] finished in
            Task { @MainActor [weak self] in
                self?.handleEngineSeekCompletion(
                    target: target,
                    generation: generation,
                    finished: finished
                )
            }
        }
    }

    private func handleEngineSeekCompletion(
        target: TimeInterval,
        generation: UInt64,
        finished: Bool
    ) {
        guard !isClosed, generation == seekGeneration else { return }
        handleEngineSeekFinished(target: target, succeeded: finished)
    }

    /// Called by the engine when a seek request resolves. A failed seek
    /// clears the pending target and reloads the stream at the target once.
    public func handleEngineSeekFinished(target: TimeInterval, succeeded: Bool) {
        guard !isClosed,
              let pending = pendingSeekTarget,
              abs(pending - target) <= 0.001 else { return }
        cancelSeekWatchdog()
        pendingSeekTarget = nil
        seekTorrentProgressObserved = false
        if succeeded {
            return
        }
        guard !seekRecoveryAttempted else { return }
        seekRecoveryAttempted = true
        reloadPlaybackForSeekRecovery(at: target)
    }

    private func armSeekWatchdog(generation: UInt64) {
        cancelSeekWatchdog()
        let delay = seekWatchdogDelay
        seekWatchdogTask = Task { [weak self] in
            let nanoseconds = UInt64(max(0.001, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.handleSeekWatchdogFired(generation: generation)
        }
    }

    private func cancelSeekWatchdog() {
        seekWatchdogTask?.cancel()
        seekWatchdogTask = nil
    }

    private func handleSeekWatchdogFired(generation: UInt64) {
        seekWatchdogTask = nil
        guard !isClosed,
              generation == seekGeneration,
              let target = pendingSeekTarget else { return }
        if isStreamingTorrent, seekTorrentProgressObserved {
            seekTorrentProgressObserved = false
            // A torrent that is actively adding pieces is not hung; defer the
            // reload fallback until progress stops, but never past a bounded
            // wait that would leave the HUD stuck on "Seeking".
            if Date().timeIntervalSince(seekStartedAt) < seekWatchdogDelay * 4 {
                armSeekWatchdog(generation: generation)
            } else {
                pendingSeekTarget = nil
            }
            return
        }
        pendingSeekTarget = nil
        guard !seekRecoveryAttempted else { return }
        seekRecoveryAttempted = true
        reloadPlaybackForSeekRecovery(at: target)
    }

    public func skipActiveSegment() {
        guard let segment = activeSkipSegment else { return }
        handledSkipSegmentIDs.insert(segment.id)
        autoSkippedSegmentIDs.insert(segment.id)
        let target = clampedTime(segment.endTime)
        beginImmediateSeek(to: target)
        updateActiveSkipSegment()
    }

    public func setPlaybackSpeed(_ speed: Double) {
        let clamped = min(2.0, max(0.5, speed))
        playbackRate = clamped
        engine?.playbackRate = clamped
    }

    public func setVolume(_ newValue: Double) {
        let clamped = min(1.0, max(0.0, newValue))
        volume = clamped
        engine?.volume = clamped
    }

    public func adjustVolume(by delta: Double) {
        setVolume(volume + delta)
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        engine?.isMuted = muted
    }

    public func toggleMute() {
        setMuted(!isMuted)
    }

    public func setAspectMode(_ mode: PlayerAspectMode) {
        aspectMode = mode
        engine?.setAspectMode(mode)
    }

    public func toggleAspectMode() {
        setAspectMode(aspectMode.toggled)
    }

    public func togglePictureInPicture() {
        setPictureInPictureActive(!isPictureInPictureActive)
    }

    public func setPictureInPictureActive(_ active: Bool) {
        isPictureInPictureActive = active
        engine?.setPictureInPictureEnabled(active)
    }

    // MARK: - Engine callbacks

    public func handleEngineReady(duration: TimeInterval) {
        if duration > 0 {
            self.duration = duration
            if currentTime > duration {
                currentTime = duration
            }
        }
        isBuffering = false
        normalizeBufferedTime()
        recomputeCachedBarRanges()
        updateActiveSkipSegment()
        if redrawsPausedFrameWhenReady {
            redrawsPausedFrameWhenReady = false
            engine?.seek(to: currentTime)
        }
    }

    public func handleEngineState(isPlaying: Bool, isBuffering: Bool? = nil) {
        let wasPlaying = self.isPlaying
        self.isPlaying = isPlaying
        if let isBuffering {
            self.isBuffering = isBuffering
            if !isBuffering, pendingRelativeSeekTask == nil {
                pendingSeekTarget = nil
                cancelSeekWatchdog()
                seekTorrentProgressObserved = false
            }
        }
        if isPlaying, isBuffering != true {
            noteVideoPlayed()
            markPlaybackRecoveredIfNeeded()
            // Whatever path got playback running again (seek, reconnect,
            // viewer retry), the error card must clear as soon as playback is
            // actually running.
            clearPlaybackError()
        }
        if wasPlaying && !isPlaying && !isClosed {
            scheduleProgressSave()
        }
    }

    public func handlePlaybackError(_ error: Error) {
        handlePlaybackError(PlaybackErrorMapper.presentation(for: error))
    }

    public func handlePlaybackError(_ message: String) {
        handlePlaybackError(PlaybackErrorMapper.presentation(forTechnicalMessage: message))
    }

    private func handlePlaybackError(_ presentation: PlaybackErrorPresentation) {
        cancelPendingRelativeSeek()
        guard !isClosed else {
            presentPlaybackError(presentation)
            isBuffering = false
            isPlaying = false
            return
        }
        guard !stoppedAtWebPage else { return }
        checkForWebPage(after: 0)
        // A retry is already queued for this failure; ignore duplicate
        // callbacks (e.g. `.error` state followed by `finish(error:)`).
        guard recoveryTask == nil else { return }

        if canAttemptDropRecovery, isWorthRetrying(presentation.kind) {
            log(.reconnect, presentation)
            scheduleDropRecovery()
            return
        }

        log(.error, presentation)
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        presentPlaybackError(presentation)
        isBuffering = false
        isPlaying = false
        bufferedTime = currentTime
    }

    /// Adds to the local playback log, in order.
    private func log(_ kind: PlaybackLog.Event.Kind, _ failure: PlaybackErrorPresentation? = nil) {
        guard let playbackLog else { return }
        let stream = currentStream.stream
        var event = PlaybackLog.Event(
            kind: kind,
            source: stream.isTorrent ? "torrent" : stream.webURL == nil ? "file" : "direct",
            host: stream.webURL?.host,
            error: failure?.kind.rawValue,
            errorCode: failure?.code,
            secondsSinceLoad: lastLoadAt.map { (Date().timeIntervalSince($0) * 10).rounded() / 10 }
        )
        if stream.isTorrent, let status = lastTorrentStatus {
            event.torrentState = status.state
            event.peers = status.livePeers
            event.downloadSpeedBps = status.downloadSpeedBps
            event.progress = status.totalBytes > 0
                ? Double(status.progressBytes) / Double(status.totalBytes)
                : nil
        }
        let previous = lastLogWrite
        lastLogWrite = Task {
            await previous?.value
            await playbackLog.record(event)
        }
    }

    private func noteVideoPlayed() {
        guard !hasPlayedCurrentStream else { return }
        hasPlayedCurrentStream = true
        failedStreamKeys.remove(StreamRanker.deduplicationKey(for: currentStream.stream))
        log(.playing)
        cancelWebPageCheck()
        guard let webPageLinks, let url = currentStream.stream.webURL,
              webPageLinks.contains(url) else { return }
        webPageLinks.forget(url)
        markWebPageStreams()
    }

    // MARK: - Links that open a web page

    private func cancelWebPageCheck() {
        webPageCheck?.cancel()
        webPageCheck = nil
        stoppedAtWebPage = false
    }

    /// Looks at what a direct link serves once it has failed, or has shown
    /// nothing for a while. A web page never becomes a video, so it ends the
    /// reconnects.
    private func checkForWebPage(after delay: TimeInterval) {
        guard let webPageLinks, !isClosed, !hasPlayedCurrentStream,
              let url = currentStream.stream.webURL else { return }
        let streamID = currentStream.stream.id
        let requestHeaders = currentStream.stream.headers
        webPageCheck?.cancel()
        webPageCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled,
                  await webPageLinks.opensWebPage(url, headers: requestHeaders),
                  !Task.isCancelled, let self,
                  !self.isClosed, !self.hasPlayedCurrentStream,
                  self.currentStream.stream.id == streamID else { return }
            webPageLinks.remember(url)
            self.markWebPageStreams()
            self.stopAtWebPage()
        }
    }

    private func stopAtWebPage() {
        stoppedAtWebPage = true
        log(.webPage)
        cancelPendingRelativeSeek()
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        presentPlaybackError(PlaybackErrorPresentation(kind: .webPage))
        isBuffering = false
        isPlaying = false
        bufferedTime = currentTime
        engine?.stop()
    }

    private func markWebPageStreams() {
        guard let webPageLinks else { return }
        func marked(_ ranked: RankedStream) -> RankedStream {
            var ranked = ranked
            ranked.opensWebPage = ranked.stream.webURL.map(webPageLinks.contains) ?? false
            return ranked
        }
        currentStream = marked(currentStream)
        availableStreams = availableStreams.map(marked)
    }

    private func presentPlaybackError(_ error: Error) {
        presentPlaybackError(PlaybackErrorMapper.presentation(for: error))
    }

    private func presentPlaybackError(_ presentation: PlaybackErrorPresentation) {
        errorMessage = presentation.message
        errorDetail = presentation.technicalDetail
        errorKind = presentation.kind
        failedStreamKeys.insert(StreamRanker.deduplicationKey(for: currentStream.stream))
    }

    private func clearPlaybackError() {
        if errorMessage != nil { errorMessage = nil }
        if errorDetail != nil { errorDetail = nil }
        if errorKind != nil { errorKind = nil }
    }

    public func handlePlaybackEnded() async {
        cancelPendingRelativeSeek()
        if duration > 0 {
            currentTime = duration
        }
        normalizeBufferedTime()
        didReachEnd = true
        isNearEnd = true
        isPlaying = false
        updateActiveSkipSegment()
        await persistWatchProgress(isCompleted: true)
    }

    public func updatePlaybackTime(_ time: TimeInterval, duration newDuration: TimeInterval? = nil) {
        if let newDuration, newDuration > 0, newDuration != duration {
            duration = newDuration
        }
        if let target = pendingSeekTarget {
            if pendingRelativeSeekTask != nil {
                // A coalesced relative seek is still debouncing; ignore stale
                // engine ticks reported before the seek is dispatched.
                return
            }
            if abs(time - target) <= Self.seekArrivalTolerance {
                pendingSeekTarget = nil
                cancelSeekWatchdog()
                seekTorrentProgressObserved = false
            } else {
                // The seek has not landed yet; ignore a stale tick so the
                // playhead cannot jump back to the pre-seek position.
                recomputeCachedBarRanges()
                return
            }
        }
        let clamped = max(0, time)
        let didAdvance = clamped > currentTime + 0.000_001
        currentTime = clamped
        if didAdvance {
            noteVideoPlayed()
            // Time advancing is proof playback is actually running, so clear
            // any error card even if state callbacks lag behind.
            clearPlaybackError()
        }
        updateActiveSkipSegment()
        evaluateAutoSkipIfNeeded()
        updateNearEnd()
        normalizeBufferedTime()
        recomputeCachedBarRanges()
        if isRecoveringFromDrop, isPlaying, !isBuffering {
            markPlaybackRecoveredIfNeeded()
        }
        if abs(currentTime - lastCheckpointTime) >= progressCheckpointInterval {
            lastCheckpointTime = currentTime
            scheduleProgressSave()
        }
    }

    private func updateNearEnd() {
        let near = duration > 0
            && (duration - currentTime <= 60 || activeSkipSegment?.kind == .outro)
        if isNearEnd != near { isNearEnd = near }
    }

    /// Surfaces the engine's cached/buffered far edge (KSPlayer `playableTime`).
    public func updateBufferedTime(_ playableTime: TimeInterval) {
        guard !isClosed, playableTime.isFinite else { return }
        let lower = max(0, currentTime)
        let upper = effectiveDuration
        var candidate = max(0, playableTime)
        if upper > 0 {
            candidate = min(candidate, max(upper, lower))
        }
        let next = max(lower, candidate)
        if bufferedTime != next { bufferedTime = next }
        recomputeCachedBarRanges()
    }

    /// What the engine still has on disk of an online video.
    public func updateStreamCachedTimes(_ times: [ClosedRange<TimeInterval>]) {
        guard !isClosed, times != streamCachedTimes else { return }
        streamCachedTimes = times
        recomputeCachedBarRanges()
    }

    // MARK: - Buffering, seek & drop-recovery helpers

    private func cancelPendingRelativeSeek() {
        pendingRelativeSeekTask?.cancel()
        pendingRelativeSeekTask = nil
        pendingSeekTarget = nil
        cancelSeekWatchdog()
    }

    private func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    /// Keeps `bufferedTime` within `[currentTime, effectiveDuration]`.
    private func normalizeBufferedTime() {
        let lower = max(0, currentTime)
        var value = max(bufferedTime, lower)
        let upper = effectiveDuration
        if upper > 0 {
            value = min(value, max(upper, lower))
        }
        if bufferedTime != value { bufferedTime = value }
    }

    private var canAttemptDropRecovery: Bool {
        isStarted
            && !isClosed
            && playbackURL != nil
            && engine != nil
            && recoveryAttempts < maxRecoveryAttempts
    }

    /// Some failures come back the same on every try. A torrent's local URL is
    /// the exception: "not found" there means the engine renumbered it.
    private func isWorthRetrying(_ kind: PlaybackErrorKind) -> Bool {
        switch kind {
        case .accessDenied, .notFound:
            return activeTorrent != nil
        case .invalidData:
            return hasPlayedCurrentStream
        default:
            return true
        }
    }

    private func scheduleDropRecovery() {
        recoveryAttempts += 1
        isRecoveringFromDrop = true
        clearPlaybackError()
        isBuffering = true
        isPlaying = false
        bufferedTime = currentTime
        let delay = recoveryBackoffBase * pow(2, Double(recoveryAttempts - 1))
        recoveryTask = Task { [weak self] in
            if delay > 0 {
                let nanoseconds = UInt64(max(0.001, delay) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
            guard !Task.isCancelled, let self else { return }
            await self.performDropRecovery()
        }
    }

    private func performDropRecovery() async {
        guard !isClosed, isRecoveringFromDrop, playbackURL != nil else {
            recoveryTask = nil
            return
        }
        if activeTorrent != nil {
            await reprepareActiveTorrent(staysPaused: pausedByViewer)
        } else {
            recoveryTask = nil
            reloadEngine(at: currentTime)
            if pausedByViewer { holdPausedAfterReload() }
        }
    }

    private func reloadPlaybackForSeekRecovery(at target: TimeInterval) {
        guard !isClosed, playbackURL != nil else { return }
        guard activeTorrent != nil else {
            reloadEngine(at: target)
            return
        }
        currentTime = clampedTime(target)
        // A recovery already under way loads at the newest position.
        guard recoveryTask == nil, !isPreparingForViewer else { return }
        isBuffering = true
        isPlaying = false
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            await self.reprepareActiveTorrent(staysPaused: self.pausedByViewer)
        }
    }

    /// Runs the whole torrent preparation again, because an engine restart
    /// changes both the local server's port and the torrent's ID. The peers of
    /// a torrent that is still running are kept. Runs inside `recoveryTask`.
    private func reprepareActiveTorrent(staysPaused: Bool) async {
        guard !Task.isCancelled, !isClosed else { return }
        let target = currentStream
        playbackGeneration &+= 1
        let generation = playbackGeneration
        do {
            let prepared = try await preparePlayback(for: target)
            guard !Task.isCancelled, isCurrent(generation, streamID: target.stream.id) else {
                await discard(prepared)
                return
            }
            recoveryTask = nil
            activate(prepared)
            reloadEngine(at: currentTime)
            if staysPaused || pausedByViewer { holdPausedAfterReload() }
        } catch {
            guard !Task.isCancelled, isCurrent(generation, streamID: target.stream.id) else { return }
            recoveryTask = nil
            handlePlaybackError(error)
        }
    }

    private func holdPausedAfterReload() {
        redrawsPausedFrameWhenReady = true
        isRecoveringFromDrop = false
        isBuffering = false
        engine?.pause()
    }

    /// Shared reload path for drop and seek recovery; always reselects the
    /// chosen audio/subtitle tracks once the engine enumerates them again.
    private func reloadEngine(at time: TimeInterval) {
        guard !isClosed, let playbackURL else { return }
        cancelPendingRelativeSeek()
        let startAt = clampedTime(time)
        currentTime = startAt
        bufferedTime = startAt
        recomputeCachedBarRanges()
        isBuffering = true
        isPlaying = false
        embeddedSubtitleDisplay = .empty
        needsTrackReselection = true
        engine?.setExpectedFileSize(activeTorrent?.fileSizeBytes ?? 0)
        engine?.load(url: playbackURL, headers: headers, startTime: startAt)
    }

    /// Clears recovery state once playback is running smoothly again, resetting
    /// the retry budget for any future drop.
    private func markPlaybackRecoveredIfNeeded() {
        guard isRecoveringFromDrop || recoveryAttempts > 0 else { return }
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        clearPlaybackError()
    }

    func flushPlaybackLog() async {
        await lastLogWrite?.value
    }

    /// Waits for any in-flight periodic/pause Watch Progress persistence.
    public func flushPendingProgressSave() async {
        await pendingProgressSaveTask?.value
    }

    // MARK: - Skip Segments

    public func ingestChapters(_ newChapters: [PlayerChapter]) async {
        chapters = newChapters
        guard isStarted, !isClosed else { return }
        let resolved = await skipSegmentResolver.resolve(
            for: title,
            episode: episode,
            episodeLength: effectiveDuration > 0 ? effectiveDuration : nil,
            embeddedChapters: embeddedSkipCandidateSegments()
        )
        guard !isClosed else { return }
        applySkipSegments(resolved)
    }

    public func applySkipSegments(_ segments: [SkipSegment]) {
        skipSegments = segments.filter(\.isValid).sorted { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            return lhs.endTime < rhs.endTime
        }
        updateActiveSkipSegment()
        evaluateAutoSkipIfNeeded()
    }

    public func updateActiveSkipSegment() {
        let current = currentTime
        let matching = skipSegments.filter { segment in
            segment.isValid && current >= segment.startTime && current < segment.endTime
        }
        let next = matching.max { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
            return Self.skipKindOrder(lhs.kind) < Self.skipKindOrder(rhs.kind)
        }
        if activeSkipSegment != next { activeSkipSegment = next }
    }

    private static func skipKindOrder(_ kind: SkipSegmentKind) -> Int {
        switch kind {
        case .recap: return 0
        case .intro: return 1
        case .outro: return 2
        }
    }

    private func autoSkipEnabled(for kind: SkipSegmentKind) -> Bool {
        let preferences = profileManager.activeProfile?.playbackPreferences
            ?? profileManager.profiles.first(where: { $0.id == profileID })?.playbackPreferences
            ?? PlaybackPreferences()
        switch kind {
        case .intro:
            return preferences.autoSkipIntro
        case .recap:
            return preferences.autoSkipRecap
        case .outro:
            return preferences.autoSkipOutro
        }
    }

    @discardableResult
    private func evaluateAutoSkipIfNeeded() -> Bool {
        guard !isClosed, let segment = activeSkipSegment else { return false }
        guard !autoSkippedSegmentIDs.contains(segment.id) else { return false }
        guard autoSkipEnabled(for: segment.kind) else { return false }
        autoSkippedSegmentIDs.insert(segment.id)
        handledSkipSegmentIDs.insert(segment.id)
        let target = clampedTime(segment.endTime)
        beginImmediateSeek(to: target)
        updateActiveSkipSegment()
        return true
    }

    private func clampedTime(_ raw: TimeInterval) -> TimeInterval {
        let upper = effectiveDuration
        if upper > 0 {
            return min(max(0, raw), upper)
        }
        return max(0, raw)
    }

    // MARK: - Subtitles & audio

    public func adjustSubtitleDelay(by delta: Double) {
        subtitleStyle.adjustDelay(by: delta)
        engine?.refreshEmbeddedSubtitle()
    }

    public func resetSubtitleDelay() {
        subtitleStyle.delaySeconds = 0
        engine?.refreshEmbeddedSubtitle()
    }

    public func selectAudioTrack(_ track: PlayerTrack) {
        selectedAudioTrackID = track.id
        engine?.selectAudioTrack(track)
    }

    public func selectSubtitleTrack(_ track: PlayerTrack?) async {
        recordManualSubtitleChoice(track)
        await applySubtitleTrack(track)
    }

    public func updateEmbeddedSubtitle(_ display: EmbeddedSubtitleDisplay, trackID: String) {
        guard !isClosed, selectedSubtitleTrackID == trackID else { return }
        guard embeddedSubtitleTracks.contains(where: { $0.id == trackID }) else { return }
        if embeddedSubtitleDisplay != display {
            embeddedSubtitleDisplay = display
        }
    }

    public func updateEngineTracks(audio: [PlayerTrack], subtitle: [PlayerTrack]) {
        embeddedAudioTracks = audio
        embeddedSubtitleTracks = subtitle
        hasEnumeratedEmbeddedTracks = true
        if selectedAudioTrackID == nil {
            selectedAudioTrackID = audio.first?.id
        } else if let selected = selectedAudioTrackID,
                  !audio.contains(where: { $0.id == selected }) {
            selectedAudioTrackID = audio.first?.id
        }
        if let selected = selectedSubtitleTrackID,
           !subtitleTracks.contains(where: { $0.id == selected }) {
            selectedSubtitleTrackID = nil
            subtitleCues = []
            embeddedSubtitleDisplay = .empty
            engine?.selectSubtitleTrack(nil)
            subtitleSelectionResolved = false
        }
        if needsTrackReselection {
            needsTrackReselection = false
            if let track = audio.first(where: { $0.id == selectedAudioTrackID }),
               track.id != audio.first?.id {
                engine?.selectAudioTrack(track)
            }
            if let track = subtitle.first(where: { $0.id == selectedSubtitleTrackID }) {
                engine?.selectSubtitleTrack(track)
            }
        }
        applyPendingSubtitleSelection()
    }

    private func resetSubtitleStateForPlayback() {
        selectedSubtitleTrackID = nil
        subtitleCues = []
        embeddedSubtitleDisplay = .empty
        subtitleErrorMessage = nil
        embeddedSubtitleTracks = []
        externalSubtitleTracks = []
        hasEnumeratedEmbeddedTracks = false
        subtitleSelectionResolved = false
        needsTrackReselection = false
    }

    private func recordManualSubtitleChoice(_ track: PlayerTrack?) {
        subtitleSelectionResolved = true
        guard let track else {
            manualSubtitleChoice = .off
            return
        }
        let key = SubtitleTrackMatcher.canonicalLanguage(track.language)
            ?? SubtitleTrackMatcher.canonicalLanguage(track.name)
            ?? track.language?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? track.name
        manualSubtitleChoice = .language(key)
    }

    private func applyPendingSubtitleSelection() {
        guard !isClosed, !subtitleSelectionResolved, hasEnumeratedEmbeddedTracks else { return }
        if let choice = manualSubtitleChoice {
            switch choice {
            case .off:
                selectedSubtitleTrackID = nil
                subtitleCues = []
                embeddedSubtitleDisplay = .empty
                engine?.selectSubtitleTrack(nil)
                subtitleSelectionResolved = true
            case .language(let code):
                guard let track = SubtitleTrackMatcher.preferredTrack(
                    from: subtitleTracks,
                    preference: code,
                    deviceLanguages: []
                ) else { return }
                applyAutomaticSubtitleTrack(track)
            }
            return
        }
        let preference = currentSubtitleLanguagePreference()
        if SubtitleTrackMatcher.isOff(preference) {
            subtitleSelectionResolved = true
            return
        }
        guard let track = SubtitleTrackMatcher.preferredTrack(
            from: subtitleTracks,
            preference: preference,
            deviceLanguages: deviceLanguages
        ) else { return }
        applyAutomaticSubtitleTrack(track)
    }

    private func currentSubtitleLanguagePreference() -> String? {
        let preferences = profileManager.activeProfile?.playbackPreferences
            ?? profileManager.profiles.first(where: { $0.id == profileID })?.playbackPreferences
            ?? PlaybackPreferences()
        return preferences.subtitleLanguage
    }

    private func applyAutomaticSubtitleTrack(_ track: PlayerTrack) {
        // A forced track covers little dialogue, so a full external track that
        // arrives later may still replace it.
        subtitleSelectionResolved = !track.isForced
        guard selectedSubtitleTrackID != track.id else { return }
        selectedSubtitleTrackID = track.id
        subtitleCues = []
        embeddedSubtitleDisplay = .empty
        subtitleErrorMessage = nil
        if track.isEmbedded {
            engine?.selectSubtitleTrack(track)
            return
        }
        engine?.selectSubtitleTrack(nil)
        guard let url = track.externalURL else { return }
        Task { [weak self] in
            await self?.loadExternalSubtitle(track: track, url: url)
        }
    }

    private func applySubtitleTrack(_ track: PlayerTrack?) async {
        guard let track else {
            selectedSubtitleTrackID = nil
            subtitleCues = []
            embeddedSubtitleDisplay = .empty
            subtitleErrorMessage = nil
            engine?.selectSubtitleTrack(nil)
            return
        }
        if track.isEmbedded {
            selectedSubtitleTrackID = track.id
            subtitleCues = []
            embeddedSubtitleDisplay = .empty
            subtitleErrorMessage = nil
            engine?.selectSubtitleTrack(track)
            return
        }
        guard let url = track.externalURL else {
            selectedSubtitleTrackID = track.id
            subtitleCues = []
            embeddedSubtitleDisplay = .empty
            subtitleErrorMessage = nil
            engine?.selectSubtitleTrack(nil)
            return
        }
        selectedSubtitleTrackID = track.id
        subtitleCues = []
        embeddedSubtitleDisplay = .empty
        subtitleErrorMessage = nil
        engine?.selectSubtitleTrack(nil)
        await loadExternalSubtitle(track: track, url: url)
    }

    private func loadExternalSubtitle(track: PlayerTrack, url: URL) async {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        let requestHeaders = SubtitleHeaderPolicy.headers(
            for: url,
            streamURL: playbackURL,
            streamHeaders: currentStream.stream.headers
        )
        for (key, value) in requestHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        do {
            let (data, response) = try await subtitleSession.data(for: request)
            if let http = response as? HTTPURLResponse,
               !(200...299).contains(http.statusCode) {
                guard selectedSubtitleTrackID == track.id, !isClosed else { return }
                subtitleErrorMessage = "Subtitles failed with HTTP status \(http.statusCode)."
                subtitleCues = []
                return
            }
            let cues = SubtitleParser.parse(data: data)
            guard selectedSubtitleTrackID == track.id, !isClosed else { return }
            subtitleCues = cues
            if cues.isEmpty {
                subtitleErrorMessage = "No subtitle cues found in \(track.name)."
            }
        } catch {
            guard selectedSubtitleTrackID == track.id, !isClosed else { return }
            subtitleErrorMessage = error.localizedDescription
            subtitleCues = []
        }
    }

    // MARK: - Watch Progress

    private func loadSavedResumePosition() {
        guard let profileID, !startsFromBeginning else {
            resumeTime = 0
            lastCheckpointTime = 0
            return
        }
        let target = watchTarget
        if let saved = profileManager.watchProgress(for: profileID)
            .first(where: { $0.target == target }),
           !saved.isCompleted,
           saved.positionSeconds > 0 {
            resumeTime = saved.positionSeconds
        } else {
            resumeTime = 0
        }
        lastCheckpointTime = resumeTime
    }

    private func scheduleProgressSave(isCompleted: Bool? = nil) {
        pendingProgressSaveTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.persistWatchProgress(isCompleted: isCompleted)
        }
    }

    @discardableResult
    private func persistWatchProgress(isCompleted: Bool? = nil) async -> WatchProgress? {
        guard let profileID else { return nil }
        let position = max(0, currentTime)
        // Nothing played, so the position from before still counts.
        if startsFromBeginning, position == 0 { return nil }
        let total = effectiveDuration
        let completed = isCompleted
            ?? (didReachEnd || (total > 0 && position >= total * 0.9))
        let progress = WatchProgress(
            profileID: profileID,
            target: watchTarget,
            positionSeconds: position,
            durationSeconds: total,
            isCompleted: completed,
            updatedAt: Date()
        )
        try? await profileManager.upsertWatchProgress(
            progress,
            title: title,
            stream: playedStream
        )
        lastCheckpointTime = position
        return progress
    }

    private func triggerBackgroundScrobble(progress: WatchProgress) {
        guard let syncCoordinator,
              let profile = profileManager.profiles.first(where: { $0.id == progress.profileID }) else {
            return
        }
        let traktCredentials = profile.traktCredentials
        let simklCredentials = profile.simklCredentials
        let traktClient = syncCoordinator.traktClient
        let simklClient = syncCoordinator.simklClient
        let title = self.title
        let action: ScrobbleAction = progress.isCompleted ? .stop : .pause
        let percent = progress.progressFraction * 100
        let target = progress.target
        pendingScrobbleTask = Task {
            if let credentials = traktCredentials,
               !credentials.accessToken.isEmpty,
               let traktClient {
                try? await traktClient.scrobble(
                    action: action,
                    target: target,
                    progress: percent,
                    accessToken: credentials.accessToken,
                    title: title
                )
            }
            if let credentials = simklCredentials,
               !credentials.accessToken.isEmpty,
               let simklClient {
                try? await simklClient.scrobble(
                    action: action,
                    target: target,
                    progress: percent,
                    accessToken: credentials.accessToken,
                    title: title
                )
            }
        }
    }

    // MARK: - Stream preparation

    private struct PreparedPlayback {
        var url: URL
        var headers: [String: String]
        var torrent: PreparedTorrentStream?
    }

    private func preparePlayback(for ranked: RankedStream) async throws -> PreparedPlayback {
        let stream = ranked.stream
        if ranked.isLocalDownload {
            if case .direct(let url) = stream.source, url.isFileURL {
                if FileManager.default.fileExists(atPath: url.path) {
                    return PreparedPlayback(url: url, headers: [:], torrent: nil)
                }
                if let local = downloadManager?.localPlaybackURL(
                    titleID: title.id,
                    episodeID: episode?.id
                ) {
                    return PreparedPlayback(url: local, headers: [:], torrent: nil)
                }
                return PreparedPlayback(url: url, headers: [:], torrent: nil)
            }
            if let local = downloadManager?.localPlaybackURL(
                titleID: title.id,
                episodeID: episode?.id
            ) {
                return PreparedPlayback(url: local, headers: [:], torrent: nil)
            }
        }

        switch stream.source {
        case .direct(let url):
            if url.isFileURL {
                return PreparedPlayback(url: url, headers: [:], torrent: nil)
            }
            return PreparedPlayback(url: url, headers: stream.headers, torrent: nil)
        case .torrent:
            let prepared = try await streamCacheManager.prepareStream(
                stream: stream,
                titleID: title.id,
                episodeID: episode?.id
            )
            return PreparedPlayback(
                url: prepared.streamURL,
                headers: stream.headers,
                torrent: prepared
            )
        }
    }

    private func installPreparedPlayback(_ prepared: PreparedPlayback, startAt: TimeInterval) {
        cancelPendingRelativeSeek()
        cancelRecovery()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        seekRecoveryAttempted = false
        seekTorrentProgressObserved = false
        currentTime = startAt
        resumeTime = startAt
        bufferedTime = clampedTime(startAt)
        isBuffering = true
        clearPlaybackError()
        resetSubtitleStateForPlayback()
        activate(prepared)
        engine?.setExpectedFileSize(prepared.torrent?.fileSizeBytes ?? 0)
        engine?.load(url: prepared.url, headers: prepared.headers, startTime: startAt)
        checkForWebPage(after: webPageCheckDelay)
        if pausedByViewer { holdPausedAfterReload() }
    }

    /// Makes `prepared` the session's source without touching the engine.
    private func activate(_ prepared: PreparedPlayback) {
        activeTorrent = prepared.torrent
        activeTorrentID = prepared.torrent?.torrentID
        activeTorrentInfoHash = prepared.torrent?.infoHash
        playbackURL = prepared.url
        headers = prepared.headers
        torrentCachedRanges = []
        streamCachedTimes = []
        cachedBarRanges = []
        lastTorrentProgressBytes = nil
        lastTorrentStatus = nil
        if let torrent = prepared.torrent {
            startTorrentStatsPolling(torrentID: torrent.torrentID)
        } else {
            stopTorrentStatsPolling()
            torrentStats = nil
        }
    }

    private func stopActiveTorrentSession() async {
        guard let torrent = activeTorrent else { return }
        activeTorrent = nil
        activeTorrentID = nil
        activeTorrentInfoHash = nil
        await streamCacheManager.stopStreamingSession(
            torrentID: torrent.torrentID,
            infoHash: torrent.infoHash
        )
    }

    // MARK: - Torrent stats polling

    private func startTorrentStatsPolling(torrentID: Int) {
        stopTorrentStatsPolling()
        resetTorrentStallClock()
        guard torrentEngine != nil else { return }
        let interval = torrentPollInterval
        torrentPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshTorrentStats(torrentID: torrentID)
                if Task.isCancelled { return }
                self.checkForStalledTorrent()
                let nanoseconds = UInt64(max(0.001, interval) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
        }
    }

    private func stopTorrentStatsPolling() {
        torrentPollTask?.cancel()
        torrentPollTask = nil
    }

    private func resetTorrentStallClock() {
        torrentStallSeconds = 0
        lastStallCheck = nil
    }

    /// The local server never times a read out, so a torrent without data
    /// would keep the viewer waiting forever. Fails the Stream once it has
    /// waited `torrentStallLimit` with no download speed and no progress.
    private func checkForStalledTorrent() {
        let isWaiting = isBuffering && !pausedByViewer && errorMessage == nil
            && recoveryTask == nil && !isPreparingForViewer
        let needsData = lastTorrentStatus.map { !$0.finished && $0.state != "initializing" } ?? true
        guard isWaiting, needsData else {
            resetTorrentStallClock()
            return
        }
        let now = Date()
        defer { lastStallCheck = now }
        guard let lastStallCheck else { return }
        // Time spent suspended is one long gap between checks, not waiting.
        torrentStallSeconds += min(now.timeIntervalSince(lastStallCheck), torrentPollInterval * 3)
        guard torrentStallSeconds >= torrentStallLimit else { return }

        log(.stalled)
        let hasPeers = (torrentStats?.livePeers ?? 0) > 0
        cancelPendingRelativeSeek()
        isRecoveringFromDrop = false
        recoveryAttempts = 0
        playbackGeneration &+= 1
        presentPlaybackError(PlaybackErrorPresentation(
            kind: hasPeers ? .stalledTorrent : .noPeers,
            technicalDetail: "No data for \(Int(torrentStallLimit)) seconds"
        ))
        isBuffering = false
        isPlaying = false
        bufferedTime = currentTime
        stopTorrentStatsPolling()
        engine?.stop()
        Task { await stopActiveTorrentSession() }
    }

    /// Fetches the latest `TorrentStatus` for the active torrent Stream.
    public func refreshTorrentStats() async {
        guard let torrentID = activeTorrentID else { return }
        await refreshTorrentStats(torrentID: torrentID)
    }

    private func refreshTorrentStats(torrentID: Int) async {
        guard let torrentEngine, activeTorrentID == torrentID, !isClosed else { return }
        do {
            let status = try await torrentEngine.status(torrentID: torrentID)
            guard activeTorrentID == torrentID, !isClosed else { return }
            lastTorrentStatus = status
            let previousProgress = lastTorrentProgressBytes
            if let previousProgress {
                if status.progressBytes > previousProgress {
                    seekTorrentProgressObserved = true
                    resetTorrentStallClock()
                }
            } else if status.progressBytes > 0 {
                seekTorrentProgressObserved = true
            }
            // Progress counts whole pieces only, so a large piece still on its
            // way shows up as download speed first.
            if status.downloadSpeedBps > 0 {
                seekTorrentProgressObserved = true
                resetTorrentStallClock()
            }
            lastTorrentProgressBytes = status.progressBytes
            torrentStats = TorrentPlaybackStats(status: status)
        } catch {
            // Keep last known stats while the engine settles; close/switch
            // clears them explicitly.
        }
        guard let fileIndex = activeTorrent?.fileIndex,
              activeTorrentID == torrentID,
              !isClosed else { return }
        do {
            let ranges = try await torrentEngine.cachedRanges(
                torrentID: torrentID,
                fileIndex: fileIndex
            )
            guard activeTorrentID == torrentID, !isClosed else { return }
            let sanitized = Self.sanitizedFractionRanges(ranges)
            if sanitized != torrentCachedRanges {
                if !sanitized.isEmpty {
                    seekTorrentProgressObserved = true
                }
                torrentCachedRanges = sanitized
                recomputeCachedBarRanges()
            }
        } catch {
            // Keep the previous bands until the engine can answer again.
        }
    }

    // MARK: - External subtitle discovery

    private func stremioContentID() -> String {
        if let imdbID = title.imdbID, !imdbID.isEmpty {
            if title.kind == .movie || episode == nil {
                return imdbID
            }
            if let episode {
                return "\(imdbID):\(episode.seasonNumber):\(episode.episodeNumber)"
            }
        }
        return episode?.id ?? title.id
    }

    private nonisolated static func fetchExternalSubtitleTracks(
        client: StremioAddonClient,
        addons: [Addon],
        type: String,
        id: String,
        streamSubtitles: [StreamSubtitle]
    ) async -> [PlayerTrack] {
        let addonSubtitles = await client.fetchSubtitles(
            from: addons,
            type: type,
            id: id
        )
        let combined = streamSubtitles + addonSubtitles
        var seen = Set<String>()
        var tracks: [PlayerTrack] = []
        for subtitle in combined {
            let key = "\(subtitle.url.absoluteString)|\(subtitle.language.lowercased())"
            guard seen.insert(key).inserted else { continue }
            let label = subtitle.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = label.isEmpty ? subtitle.language.uppercased() : label
            tracks.append(
                PlayerTrack(
                    id: "external:\(subtitle.url.absoluteString):\(subtitle.language)",
                    name: name,
                    language: subtitle.language,
                    isEmbedded: false,
                    externalURL: subtitle.url,
                    isImage: false,
                    isForced: SubtitleTrackMatcher.isForced(name: name),
                    isHearingImpaired: SubtitleTrackMatcher.isHearingImpaired(name: name)
                )
            )
        }
        return tracks
    }

    // MARK: - Embedded chapters

    private func embeddedSkipCandidateSegments() -> [SkipSegment] {
        let targetID = episode?.id ?? title.id
        return Self.skipSegments(from: chapters, targetID: targetID)
    }

    /// Maps embedded media chapters whose titles indicate intro, recap, or
    /// outro/credits into Skip Segments.
    public static func skipSegments(
        from chapters: [PlayerChapter],
        targetID: String
    ) -> [SkipSegment] {
        var result: [SkipSegment] = []
        for chapter in chapters {
            guard chapter.startTime >= 0, chapter.endTime > chapter.startTime else { continue }
            let lower = chapter.title.lowercased()
            let tokens = lower
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            let kind: SkipSegmentKind?
            if tokens.contains("recap") || tokens.contains("previously") {
                kind = .recap
            } else if tokens.contains("intro") || tokens.contains("opening") || tokens.contains("op") {
                kind = .intro
            } else if tokens.contains("outro") || tokens.contains("ending")
                || tokens.contains("credits") || tokens.contains("ed") {
                kind = .outro
            } else {
                kind = nil
            }
            guard let kind else { continue }
            let segment = SkipSegment(
                kind: kind,
                startTime: chapter.startTime,
                endTime: chapter.endTime,
                source: "Embedded Chapters",
                targetID: targetID
            )
            if segment.isValid {
                result.append(segment)
            }
        }
        return result
    }
}
