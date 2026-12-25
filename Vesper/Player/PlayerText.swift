import Foundation

/// Every line of text the player shows, kept apart from the views so it can be
/// tested.
enum PlayerText {
    // MARK: - Time

    /// "2:47", or "1:02:47" from an hour on.
    static func time(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds).rounded(.down)) : 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// "−4:57", with a real minus sign.
    static func remaining(_ seconds: TimeInterval) -> String {
        "\u{2212}" + time(seconds)
    }

    /// "1 min 20 s" for VoiceOver and the connection line.
    static func length(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds).rounded()) : 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h" }
        if minutes > 0 { return secs > 0 ? "\(minutes) min \(secs) s" : "\(minutes) min" }
        return "\(secs) s"
    }

    // MARK: - Titles

    /// "2019 · 4K" for a film, "S1 · E3 · The Pilot · 1080p" for an Episode.
    static func subline(title: Title, episode: Episode?, stream: Stream) -> String {
        var parts: [String] = []
        if let episode {
            parts.append(episodeTag(episode))
            let name = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { parts.append(name) }
        } else if let year = VesperFormat.year(from: title.releaseDate) {
            parts.append(year)
        }
        if let quality = quality(of: stream) { parts.append(quality) }
        return parts.joined(separator: " · ")
    }

    static func episodeTag(_ episode: Episode) -> String {
        "S\(episode.seasonNumber) · E\(episode.episodeNumber)"
    }

    /// Nil when the Stream doesn't say, so the player never claims "SD".
    static func quality(of stream: Stream) -> String? {
        let label = StreamRowText.qualityLabel(stream)
        return label == StreamRowText.unknownQuality ? nil : label
    }

    static func skipTitle(_ kind: SkipSegmentKind) -> String {
        switch kind {
        case .intro: return "Skip Intro"
        case .recap: return "Skip Recap"
        case .outro: return "Skip Credits"
        }
    }

    static func speed(_ rate: Double) -> String {
        if abs(rate.rounded() - rate) < 0.001 { return "\(Int(rate.rounded()))×" }
        let text = String(format: "%.2f", rate)
        return (text.hasSuffix("0") ? String(text.dropLast()) : text) + "×"
    }

    // MARK: - Connection

    static func transferSpeed(_ bytesPerSecond: Int64) -> String {
        let value = Double(max(0, bytesPerSecond))
        if value >= 1_048_576 { return String(format: "%.1f MB/s", value / 1_048_576) }
        if value >= 1024 { return String(format: "%.0f KB/s", value / 1024) }
        return "\(Int(value)) B/s"
    }

    static func people(_ count: Int) -> String {
        count == 1 ? "1 person" : "\(count) people"
    }

    /// One line about where the video comes from, for the "…" menu.
    static func connection(
        isTorrent: Bool,
        isLocal: Bool,
        stats: TorrentPlaybackStats?,
        cachedAhead: TimeInterval
    ) -> String {
        if isLocal { return "Plays from this iPad" }
        var parts: [String] = []
        if isTorrent {
            guard let stats else { return "P2P, connecting…" }
            parts.append("P2P from \(people(stats.livePeers))")
            parts.append(transferSpeed(stats.downloadSpeedBps))
            parts.append("\(stats.bufferedPercent)% saved")
        } else {
            parts.append("Direct link")
        }
        if cachedAhead >= 1 { parts.append("\(length(cachedAhead)) loaded ahead") }
        return parts.joined(separator: ", ")
    }

    // MARK: - A Stream that stopped

    static func stoppedTitle(hasPlayed: Bool) -> String {
        hasPlayed ? "This stream stopped" : "This stream didn’t start"
    }

    static func stoppedReason(_ kind: PlaybackErrorKind) -> String {
        switch kind {
        case .connectionRefused: return "Its source refused the connection."
        case .timedOut: return "Its source took too long to answer."
        case .accessDenied: return "Its source doesn’t allow this video."
        case .notFound: return "Its source no longer has this video."
        case .serverError: return "Its source is having trouble right now."
        case .invalidData: return "The link doesn’t hold a video that can play."
        case .hostUnavailable: return "Its source can’t be reached. Check your internet too."
        case .noPeers: return "Nobody seems to be sharing it right now."
        case .stalledTorrent: return "The people sharing it aren’t sending anything."
        case .webPage: return "The link opens a web page, not a video."
        case .other: return "Something went wrong while playing it."
        }
    }

    static func stoppedMessage(
        kind: PlaybackErrorKind?,
        message: String?,
        position: TimeInterval
    ) -> String {
        let reason: String
        if let kind, message == nil || message == kind.plainMessage {
            reason = stoppedReason(kind)
        } else {
            reason = message ?? stoppedReason(.other)
        }
        guard position >= 1 else { return reason }
        return "\(reason) You were \(time(position)) in, and that’s where you’ll carry on."
    }

    /// "Next one: 1080p, direct, 96 MB".
    static func nextStream(_ ranked: RankedStream) -> String {
        var parts: [String] = []
        if let quality = quality(of: ranked.stream) { parts.append(quality) }
        let way = StreamRowText.wayLabel(for: ranked)
        parts.append(way.hasPrefix("P2P") ? way : way.prefix(1).lowercased() + way.dropFirst())
        if let size = StreamRowText.sizeLabel(ranked.stream.sizeBytes) { parts.append(size) }
        return "Next one: " + parts.joined(separator: ", ")
    }
}

extension PlayerController {
    /// The player is waiting for video instead of showing it.
    var isWaitingForVideo: Bool {
        errorMessage == nil && !didReachEnd && !isClosed
            && (isRecoveringFromDrop
                || isPreparingForViewer
                || pendingSeekTarget != nil
                || isBuffering)
    }

    var waitingText: String {
        if isRecoveringFromDrop { return "Reconnecting…" }
        if let torrentWaitDescription { return torrentWaitDescription }
        if isPreparingForViewer { return "Opening the video…" }
        if let pendingSeekTarget { return "Going to \(PlayerText.time(pendingSeekTarget))…" }
        if isStreamingTorrent, let torrentStats {
            return "Loading… · \(PlayerText.transferSpeed(torrentStats.downloadSpeedBps)) from \(PlayerText.people(torrentStats.livePeers))"
        }
        return "Loading…"
    }
}
