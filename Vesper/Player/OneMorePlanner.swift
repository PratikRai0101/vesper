import Foundation

/// One of the three cards under "Or one more" on the end page.
struct OneMoreItem: Identifiable, Equatable {
    enum Target: Equatable {
        case episode(Episode)
        case title(Title)
        case video(PickVideo)
    }

    let id: String
    let label: String
    let name: String
    let detail: String?
    let imageURL: URL?
    let target: Target
}

/// Chooses what to offer after the end: the next Episode, then something like
/// what just ended, then tonight's picks, and a video from Picks last. Never more than three, and never
/// something already watched.
enum OneMorePlanner {
    static func plan(
        finished: Title,
        nextEpisode: Episode?,
        similar: [Title],
        tonight: [TonightPick],
        video: PickVideo? = nil,
        watchedKeys: Set<String>
    ) -> [OneMoreItem] {
        var items: [OneMoreItem] = []
        var used: Set<String> = [TitleIdentity(title: finished).key]

        if let nextEpisode {
            items.append(item(for: nextEpisode, of: finished))
        }

        func add(_ title: Title, label: String) {
            let key = TitleIdentity(title: title).key
            guard items.count < (video == nil ? 3 : 2), !used.contains(key) else { return }
            used.insert(key)
            items.append(item(for: title, label: label))
        }

        let fresh = similar.filter {
            !watchedKeys.contains(TitleIdentity(title: $0).key) && $0.id != finished.id
        }
        // Cards are wide, so Titles with a wide picture come first.
        let ordered = fresh.filter { $0.backdropPath != nil } + fresh.filter { $0.backdropPath == nil }
        let picks = tonight.filter { $0.title.id != finished.id }

        for title in ordered.prefix(nextEpisode == nil ? 2 : 1) { add(title, label: "Same mood") }
        for pick in picks { add(pick.title, label: pick.eyebrow) }
        for title in ordered { add(title, label: "Same mood") }
        if let video {
            items.append(OneMoreItem(
                id: PickVideo.wideID(video.id),
                label: "From Picks",
                name: video.title,
                detail: video.seconds.map(PickLength.text),
                imageURL: video.cardArtworkURLs.first,
                target: .video(video)
            ))
        }
        return items
    }

    private static func item(for episode: Episode, of series: Title) -> OneMoreItem {
        let name = episode.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var detail = [PlayerText.episodeTag(episode)]
        if let minutes = episode.runtimeMinutes, minutes > 0 { detail.append("\(minutes) min") }
        return OneMoreItem(
            id: "episode:\(episode.id)",
            label: "Next episode",
            name: name.isEmpty ? "Episode \(episode.episodeNumber)" : name,
            detail: detail.joined(separator: " · "),
            imageURL: TMDBImageURL.backdrop(episode.stillPath ?? series.backdropPath, size: "w780"),
            target: .episode(episode)
        )
    }

    private static func item(for title: Title, label: String) -> OneMoreItem {
        OneMoreItem(
            id: "title:\(title.id)",
            label: label,
            name: title.name,
            detail: detail(for: title),
            imageURL: title.backdropPath.flatMap { TMDBImageURL.backdrop($0, size: "w780") }
                ?? TMDBImageURL.poster(title.posterPath, size: "w500"),
            target: .title(title)
        )
    }

    private static func detail(for title: Title) -> String? {
        if title.kind == .movie, let minutes = title.runtimeMinutes, minutes > 0 {
            return StreamRowText.runtimeLongLabel(minutes)
        }
        let parts = [VesperFormat.year(from: title.releaseDate), title.genres.first].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
