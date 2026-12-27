import SwiftUI

/// A poster in the Library: a Title or a video saved from Picks.
enum LibraryEntry: Identifiable, Hashable {
    case title(LibraryItemSummary)
    case video(LibraryVideo)

    var id: String {
        switch self {
        case .title(let summary): return summary.id
        case .video(let video): return "video:\(video.id)"
        }
    }
}

struct LibraryVideo: Identifiable, Hashable, Sendable {
    let video: PickVideo
    let savedAt: Date
    let status: LibraryStatus
    let started: StartedPick?
    let lastWatchedAt: Date?

    var id: String { video.id }

    /// "9 min left", "Watched" or "Not started".
    var label: String {
        switch status {
        case .watching: return started?.label ?? "Watching"
        case .watched: return "Watched"
        case .notStarted: return "Not started"
        }
    }

    static func all(in state: PicksState) -> [LibraryVideo] {
        let started = Dictionary(state.started.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return state.saved.map { saved in
            LibraryVideo(
                video: saved.video,
                savedAt: saved.date,
                status: state.status(of: saved.video),
                started: started[saved.id],
                lastWatchedAt: state.events.first {
                    $0.video.id == saved.id && ($0.kind == .finished || $0.kind == .stopped)
                }?.date
            )
        }
    }
}

/// Puts saved videos between the Titles, wherever the chosen order has them.
enum LibraryMix {
    static func entries(
        titles: [LibraryItemSummary],
        videos: [LibraryVideo],
        kind: LibraryFilter,
        status: LibraryStatusFilter,
        genre: String?,
        searchText: String,
        sort: LibrarySort
    ) -> [LibraryEntry] {
        // Videos have no genre, so asking for one leaves them out.
        guard kind == .all || kind == .videos, genre == nil else { return titles.map(LibraryEntry.title) }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = videos.filter { item in
            (status.status == nil || item.status == status.status)
                && (query.isEmpty || item.video.title.localizedCaseInsensitiveContains(query)
                    || item.video.channelName.localizedCaseInsensitiveContains(query))
        }
        .sorted { isBefore($0, $1, by: sort) }

        // Both lists are in order already.
        var result: [LibraryEntry] = []
        var next = shown[...]
        for title in titles {
            while let video = next.first, comes(video, before: title, by: sort) {
                result.append(.video(next.removeFirst()))
            }
            result.append(.title(title))
        }
        return result + next.map(LibraryEntry.video)
    }

    private static func isBefore(_ lhs: LibraryVideo, _ rhs: LibraryVideo, by sort: LibrarySort) -> Bool {
        switch sort {
        case .recentlyWatched where lhs.lastWatchedAt != rhs.lastWatchedAt:
            return (lhs.lastWatchedAt ?? .distantPast) > (rhs.lastWatchedAt ?? .distantPast)
        case .releaseDate where lhs.video.published != rhs.video.published:
            return (lhs.video.published ?? .distantPast) > (rhs.video.published ?? .distantPast)
        case .titleAZ:
            return lhs.video.title.localizedCaseInsensitiveCompare(rhs.video.title) == .orderedAscending
        case .runtime where lhs.video.seconds != rhs.video.seconds:
            return (lhs.video.seconds ?? .max) < (rhs.video.seconds ?? .max)
        default:
            return lhs.savedAt > rhs.savedAt
        }
    }

    private static func comes(_ video: LibraryVideo, before title: LibraryItemSummary, by sort: LibrarySort) -> Bool {
        switch sort {
        case .bestMatch, .rating:
            // Videos have no rating; they follow the Titles that do.
            return false
        case .recentlyAdded:
            return video.savedAt > title.item.addedAt
        case .recentlyWatched:
            guard let date = video.lastWatchedAt else { return false }
            return date > (title.lastWatchedAt ?? .distantPast)
        case .releaseDate:
            guard let published = video.video.published else { return false }
            return published.formatted(.iso8601.year().month().day()) > (title.item.title.releaseDate ?? "")
        case .titleAZ:
            return video.video.title.localizedCaseInsensitiveCompare(title.item.title.name) == .orderedAscending
        case .runtime:
            guard let seconds = video.video.seconds else { return false }
            return seconds < (title.item.title.runtimeMinutes ?? .max / 60) * 60
        }
    }
}

/// A saved video among the posters. Cut to their shape a still says nothing, so
/// it stays whole, with the title set below it like on a poster.
struct LibraryVideoCard: View {
    let item: LibraryVideo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(VesperTheme.posterAspectRatio, contentMode: .fit)
                .overlay { poster }
                .clipShape(RoundedRectangle(cornerRadius: VesperRadius.poster, style: .continuous))
                .overlay(alignment: .bottom) {
                    if item.status == .watching, let fraction = item.started?.fraction {
                        VesperProgressBar(value: fraction, height: VesperLayout.progressHeight)
                            .padding(10)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if item.status == .watched { LibraryWatchedTick() }
                }
            Text(item.video.channelName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(1)
                .padding(.top, 10)
            Text(item.label)
                .font(.system(size: 14))
                .foregroundStyle(VesperTheme.onDarkSecondary)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.video.title), video from \(item.video.channelName), \(item.label)")
    }

    private var poster: some View {
        ZStack(alignment: .top) {
            PickArtwork(video: item.video, isLarge: true, shape: .blurred)
            VStack(alignment: .leading, spacing: 0) {
                PickArtwork(video: item.video, isLarge: true, shape: .whole(.center))
                    .aspectRatio(VesperTheme.backdropAspectRatio, contentMode: .fit)
                Text(item.video.title)
                    .font(.system(size: 18, weight: .heavy))
                    .tracking(-0.3)
                    .lineLimit(5)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 14)
                    .padding(.horizontal, 12)
                // Room for the progress bar or the tick, which would hide
                // lettering up in the still.
                Spacer(minLength: item.status == .watching ? 24 : (item.status == .watched ? 40 : 12))
            }
            .foregroundStyle(.white)
        }
    }
}

struct LibraryWatchedTick: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(.black))
            .padding(10)
    }
}

extension PickVideo {
    /// A video in a row of wide cards next to films and series.
    func wideItem(eyebrow: String) -> VesperWideCardItem {
        let length = seconds.map(PickLength.text)
        return VesperWideCardItem(
            id: Self.wideID(id),
            imageURL: cardArtworkURLs.first,
            eyebrow: eyebrow,
            title: title,
            subtitle: length,
            accessibilityLabel: [eyebrow, title, length].compactMap { $0 }.joined(separator: ", ")
        )
    }

    static func wideID(_ id: String) -> String { "video:\(id)" }
}
