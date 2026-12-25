import Foundation

/// One of the three cards above the Stream list.
struct StreamTopChoice: Equatable {
    let title: String
    let ranked: RankedStream
}

/// Chooses the three Streams on top of the Stream page: Last time (or
/// Recommended when there is none), Best picture, and Smallest. The same
/// Stream never appears twice, and there are fewer than three when there are
/// fewer playable Streams.
enum StreamTopThree {
    static let lastTimeTitle = "Last time"
    static let recommendedTitle = "Recommended"
    static let bestPictureTitle = "Best picture"
    static let smallestTitle = "Smallest"
    /// The card before it already has the best picture.
    static let nextBestTitle = "Next best"
    /// A card before it is already smaller.
    static let anotherTitle = "Also good"

    static func choose(
        from ranked: [RankedStream],
        remembered: RememberedStream?,
        episodeID: String?
    ) -> [StreamTopChoice] {
        let playable = ranked.filter { $0.isAllowed && !$0.opensWebPage }
        guard !playable.isEmpty else { return [] }

        var picked = Set<String>()
        var choices: [StreamTopChoice] = []

        func key(_ ranked: RankedStream) -> String {
            StreamRanker.deduplicationKey(for: ranked.stream)
        }

        func add(_ title: String, _ candidate: RankedStream?) {
            guard let candidate, picked.insert(key(candidate)).inserted else { return }
            choices.append(StreamTopChoice(title: title, ranked: candidate))
        }

        let rememberedMatch = remembered?.bestMatch(in: playable, episodeID: episodeID)
        let first = rememberedMatch ?? playable.first
        add(
            rememberedMatch != nil ? lastTimeTitle : recommendedTitle,
            first
        )

        let afterFirst = playable.filter { !picked.contains(key($0)) }
        let bestPicture = afterFirst.max { lhs, rhs in
            let left = pictureRank(lhs)
            let right = pictureRank(rhs)
            if left != right { return left < right }
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.stream.id > rhs.stream.id
        }
        let firstIsBetter = first.map { shown in
            bestPicture.map { pictureRank(shown) >= pictureRank($0) } ?? true
        } ?? false
        add(firstIsBetter ? nextBestTitle : bestPictureTitle, bestPicture)

        let afterSecond = playable.filter { !picked.contains(key($0)) }
        let withSize = afterSecond.filter { ($0.stream.sizeBytes ?? 0) > 0 }
        let smallestPool = withSize.isEmpty ? afterSecond : withSize
        let smallest = smallestPool.min { lhs, rhs in
            if withSize.isEmpty {
                let left = StreamRowText.resolutionTier(for: lhs.stream)
                let right = StreamRowText.resolutionTier(for: rhs.stream)
                if left != right { return left < right }
                if lhs.score != rhs.score { return lhs.score < rhs.score }
                return lhs.stream.id < rhs.stream.id
            }
            let left = lhs.stream.sizeBytes ?? 0
            let right = rhs.stream.sizeBytes ?? 0
            if left != right { return left < right }
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.stream.id < rhs.stream.id
        }
        let smallestSize = smallest?.stream.sizeBytes ?? 0
        let isBeaten = smallestSize > 0 && choices.contains {
            let size = $0.ranked.stream.sizeBytes ?? 0
            return size > 0 && size < smallestSize
        }
        add(isBeaten ? anotherTitle : smallestTitle, smallest)

        return choices
    }

    private static func pictureRank(_ ranked: RankedStream) -> Int {
        let stream = ranked.stream
        let resolution = StreamRowText.resolutionTier(for: stream)
        let text = [stream.hdrFormat, stream.title].compactMap { $0 }.joined(separator: " ")
        let hdr = stream.hdrFormat ?? StreamMetadataParser.parseHDRFormat(text)
        let hdrBonus: Int
        if let hdr = hdr?.lowercased(), !hdr.isEmpty {
            if hdr.contains("dolby") || hdr.contains("vision") || hdr == "dv" {
                hdrBonus = 4
            } else if hdr.contains("hdr10+") || hdr.contains("hdr10plus") {
                hdrBonus = 3
            } else if hdr.contains("hdr10") {
                hdrBonus = 2
            } else {
                hdrBonus = 1
            }
        } else {
            hdrBonus = 0
        }
        return resolution * 10 + hdrBonus
    }
}
