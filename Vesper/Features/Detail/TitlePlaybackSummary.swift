import Foundation

/// What the main Play button will start, and the quiet line under the hero
/// buttons that says the same thing before it is pressed.
struct TitlePlaybackSummary: Equatable {
    let stream: RankedStream?
    let isRemembered: Bool
    let statusText: String
    let canPlay: Bool
    let isWaiting: Bool
}

enum TitlePlaybackPlanner {
    static func summary(
        ranked: [RankedStream],
        remembered: RememberedStream?,
        episodeID: String?,
        isFinished: Bool,
        pendingSources: Int
    ) -> TitlePlaybackSummary {
        let playable = ranked.filter { $0.isAllowed && !$0.opensWebPage }
        if let remembered,
           let match = remembered.bestMatch(in: playable, episodeID: episodeID) {
            return TitlePlaybackSummary(
                stream: match,
                isRemembered: true,
                statusText: "Uses the same stream as last time",
                canPlay: true,
                isWaiting: false
            )
        }
        if let best = playable.first {
            return TitlePlaybackSummary(
                stream: best,
                isRemembered: false,
                statusText: playLine(for: best),
                canPlay: true,
                isWaiting: false
            )
        }
        if vpnRequired(ranked) {
            return TitlePlaybackSummary(
                stream: nil,
                isRemembered: false,
                statusText: "Needs your VPN on",
                canPlay: false,
                isWaiting: false
            )
        }
        if !isFinished {
            let pending = max(0, pendingSources)
            let text: String
            if pending == 1 {
                text = "Still checking 1 source…"
            } else if pending > 1 {
                text = "Still checking \(pending) sources…"
            } else {
                text = "Still checking sources…"
            }
            return TitlePlaybackSummary(
                stream: nil,
                isRemembered: false,
                statusText: text,
                canPlay: false,
                isWaiting: true
            )
        }
        if ranked.contains(where: { $0.guardDecision.blockReason != nil }) {
            return TitlePlaybackSummary(
                stream: nil,
                isRemembered: false,
                statusText: "Needs your network rule relaxed",
                canPlay: false,
                isWaiting: false
            )
        }
        return TitlePlaybackSummary(
            stream: nil,
            isRemembered: false,
            statusText: "No streams found",
            canPlay: false,
            isWaiting: false
        )
    }

    static func playLine(for ranked: RankedStream) -> String {
        if ranked.isLocalDownload || StreamRanker.isLocalDownload(ranked.stream) {
            return "Plays from this iPad"
        }
        let quality = StreamRowText.qualityLabel(ranked.stream)
        let way = ranked.stream.isTorrent ? "P2P" : "direct"
        return "Plays in \(quality), \(way)"
    }

    /// Every Stream is a torrent and the VPN-only rule is what blocks them.
    static func vpnRequired(_ ranked: [RankedStream]) -> Bool {
        guard !ranked.isEmpty else { return false }
        return ranked.allSatisfy { ranked in
            ranked.stream.isTorrent && ranked.guardDecision.blockReason == .vpnRequired
        }
    }
}
