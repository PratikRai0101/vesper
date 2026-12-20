import Foundation

/// The Stream a Profile last watched a Title or Episode with, kept so the same
/// one can start again without asking. Direct links often expire, so their
/// address is never saved: they are found again by source and release.
public struct RememberedStream: Codable, Sendable, Equatable {
    public var titleID: String
    /// Nil for movies.
    public var episodeID: String?
    public var providerID: String?
    public var isTorrent: Bool
    /// The whole Stream, for torrents only.
    public var torrent: Stream?
    public var quality: String?
    public var hdrFormat: String?
    public var codec: String?
    public var audioFormat: String?
    public var sizeBytes: Int64?
    /// Words of the release name that stay the same between Episodes.
    public var releaseWords: Set<String>

    static let limit = 150
    static let limitPerTitle = 10

    /// Nil for Downloads: those are found on the device and always come first.
    public init?(stream: Stream, titleID: String, episodeID: String?) {
        guard !StreamRanker.isLocalDownload(stream) else { return nil }
        self.titleID = titleID
        self.episodeID = episodeID
        self.providerID = stream.providerID
        self.isTorrent = stream.isTorrent
        self.quality = stream.quality
        self.hdrFormat = stream.hdrFormat
        self.codec = stream.codec
        self.audioFormat = stream.audioFormat
        self.sizeBytes = stream.sizeBytes
        self.releaseWords = Self.releaseWords(of: stream)
        if stream.isTorrent {
            var saved = stream
            // Source IDs are list positions, which a later search reuses for
            // other Streams.
            saved.id = "remembered:\(StreamRanker.deduplicationKey(for: stream))"
            self.torrent = saved
        }
    }

    /// The Stream most like the remembered one among the candidates that may
    /// play, or nil when none comes from the same torrent or from the same
    /// source in the same quality.
    public func bestMatch(in candidates: [RankedStream], episodeID: String?) -> RankedStream? {
        let isSameEpisode = episodeID == self.episodeID
        let playable = candidates.filter { candidate in
            guard candidate.isAllowed, !candidate.opensWebPage, !candidate.isLocalDownload,
                  candidate.stream.isTorrent == isTorrent else { return false }
            return isSameEpisode || !playsSameFile(candidate.stream)
        }
        if let hash = torrent.flatMap(Self.infoHash),
           let sameTorrent = playable.first(where: { Self.infoHash($0.stream) == hash }) {
            return sameTorrent
        }
        guard let providerID else { return nil }
        let alike = playable.filter {
            $0.stream.providerID == providerID
                && $0.stream.quality?.lowercased() == quality?.lowercased()
        }
        return alike.enumerated().max { lhs, rhs in
            let left = similarity(to: lhs.element.stream)
            let right = similarity(to: rhs.element.stream)
            // The earlier entry is ranked higher and wins ties.
            return left == right ? lhs.offset > rhs.offset : left < right
        }?.element
    }

    /// A season pack listed without a file for this Episode would play the
    /// wrong one, such as the previous Episode again.
    private func playsSameFile(_ stream: Stream) -> Bool {
        guard let torrent,
              case .torrent(_, _, let savedIndex, let savedName) = torrent.source,
              case .torrent(_, _, let index, let name) = stream.source else { return false }
        return Self.infoHash(torrent) == Self.infoHash(stream)
            && ((index == nil && name == nil) || (savedIndex == index && savedName == name))
    }

    private func similarity(to stream: Stream) -> Double {
        let words = Self.releaseWords(of: stream)
        let all = words.union(releaseWords).count
        var score = all == 0 ? 0 : 3 * Double(words.intersection(releaseWords).count) / Double(all)
        if stream.hdrFormat == hdrFormat { score += 1 }
        if stream.codec == codec { score += 0.5 }
        if stream.audioFormat == audioFormat { score += 0.5 }
        if let size = stream.sizeBytes, let sizeBytes, size > 0, sizeBytes > 0 {
            score += 0.5 * Double(min(size, sizeBytes)) / Double(max(size, sizeBytes))
        }
        return score
    }

    private static func infoHash(_ stream: Stream) -> String? {
        guard case .torrent(let magnet, let hash, _, _) = stream.source else { return nil }
        return StreamCacheManager.normalizedInfoHash(hash)
            ?? StreamCacheManager.infoHash(fromMagnet: magnet)
    }

    /// Leaves out numbering, sizes, and seeder counts.
    static func releaseWords(of stream: Stream) -> Set<String> {
        var text = stream.title ?? ""
        if case .torrent(_, _, _, let fileName?) = stream.source { text += " " + fileName }
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { word in
                !word.isEmpty && word.range(
                    of: #"^(\d+|s\d+(e\d+)*|(e|ep)\d+|\d{1,2}x\d+|\d*[kmgt]i?b)$"#,
                    options: .regularExpression
                ) == nil
            }
        return Set(words)
    }
}
