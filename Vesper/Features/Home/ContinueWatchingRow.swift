import SwiftUI

struct ContinueWatchingEntry: Identifiable, Hashable {
    let progress: WatchProgress
    let title: Title
    let episodeTag: String?
    /// Set when the card offers the Episode after a finished one.
    var next: NextUpItem? = nil

    var id: String { progress.id }

    init(progress: WatchProgress, title: Title, episodeTag: String?) {
        self.progress = progress
        self.title = title
        self.episodeTag = episodeTag
    }

    /// The next Episode of a series: nothing of it was watched yet, and it
    /// stands in the row where its last Episode would.
    init(next: NextUpItem, profileID: UUID) {
        self.progress = WatchProgress(
            profileID: profileID,
            target: .episode(
                titleID: next.series.id,
                seasonNumber: next.seasonNumber,
                episodeNumber: next.episodeNumber
            ),
            positionSeconds: 0,
            durationSeconds: 0,
            isCompleted: false,
            updatedAt: next.lastWatchedAt ?? .distantPast
        )
        self.title = next.series
        self.episodeTag = next.episodeTag
        self.next = next
    }

    /// Unfinished Titles and next Episodes in one row, last watched first.
    static func row(
        unfinished: [ContinueWatchingEntry],
        nextUp: [NextUpItem],
        profileID: UUID?
    ) -> [ContinueWatchingEntry] {
        guard let profileID else { return unfinished }
        var result = unfinished
        for item in nextUp {
            let entry = ContinueWatchingEntry(next: item, profileID: profileID)
            guard !result.contains(where: { $0.id == entry.id }) else { continue }
            let index = result.firstIndex { $0.progress.updatedAt < entry.progress.updatedAt } ?? result.endIndex
            result.insert(entry, at: index)
        }
        return result
    }

    var minutesLeft: Int? {
        guard progress.durationSeconds > 0 else { return nil }
        let remaining = progress.durationSeconds - progress.positionSeconds
        return max(1, Int((remaining / 60).rounded()))
    }

    var resumeLabel: String {
        if let next { return "Next episode · \(next.episodeTag)" }
        if let minutesLeft { return "\(minutesLeft) min left" }
        return "Resume"
    }

    var imageURL: URL? {
        if let still = next?.stillPath, let url = TMDBImageURL.still(still, size: "w780") { return url }
        return TMDBImageURL.backdrop(title.backdropPath, size: "w780")
            ?? TMDBImageURL.poster(title.posterPath, size: "w500")
    }
}

/// 16:9 horizontal shelf of what to go on with: unfinished Titles and the next
/// Episode of each series.
struct ContinueWatchingRow: View {
    let entries: [ContinueWatchingEntry]
    /// Videos from Picks that were stopped partway.
    var videos: [StartedPick] = []
    /// The entry whose Stream is being looked for.
    let startingID: String?
    var cardWidth: CGFloat = 256
    let onPlay: (ContinueWatchingEntry) -> Void
    let onHold: (ContinueWatchingEntry) -> Void

    private enum Item: Identifiable {
        case title(ContinueWatchingEntry)
        case video(StartedPick)

        var id: String {
            switch self {
            case .title(let entry): return entry.id
            case .video(let video): return "video:\(video.id)"
            }
        }

        var date: Date {
            switch self {
            case .title(let entry): return entry.progress.updatedAt
            case .video(let video): return video.date
            }
        }
    }

    /// Whatever was watched last comes first. Titles keep their own order.
    private var items: [Item] {
        var result = entries.map(Item.title)
        for video in videos {
            let index = result.firstIndex { $0.date < video.date } ?? result.endIndex
            result.insert(.video(video), at: index)
        }
        return result
    }

    var body: some View {
        if !entries.isEmpty || !videos.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Continue Watching")

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items) { item in
                            switch item {
                            case .title(let entry):
                                ContinueWatchingCard(
                                    entry: entry,
                                    width: cardWidth,
                                    isStarting: startingID == entry.id,
                                    onPlay: { onPlay(entry) },
                                    onHold: { onHold(entry) }
                                )
                            case .video(let started):
                                StartedPickCard(started: started, width: cardWidth)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct StartedPickCard: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    let started: StartedPick
    let width: CGFloat

    var body: some View {
        Button {
            router.path.append(.pickPlayer(started.video))
        } label: {
            VesperLandscapeCard(
                imageURL: started.video.cardArtworkURLs.first,
                title: started.video.title,
                subtitle: started.label,
                progress: started.fraction,
                width: width
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            PickMenu(video: started.video)
            Button("Remove from this row", systemImage: "xmark", role: .destructive) {
                container.picks.forgetPosition(of: started.video)
            }
        }
        .accessibilityHint("Plays right away. Touch and hold for more options.")
    }
}

private struct ContinueWatchingCard: View {
    let entry: ContinueWatchingEntry
    let width: CGFloat
    let isStarting: Bool
    let onPlay: () -> Void
    let onHold: () -> Void

    @State private var suppressNextTap = false

    var body: some View {
        Button {
            if suppressNextTap {
                suppressNextTap = false
                return
            }
            onPlay()
        } label: {
            VesperLandscapeCard(
                imageURL: entry.imageURL,
                title: entry.title.name,
                subtitle: entry.resumeLabel,
                progress: entry.next == nil ? entry.progress.progressFraction : nil,
                width: width,
                titleSize: 16,
                titleWeight: .semibold
            )
            .overlay {
                if isStarting {
                    ZStack {
                        Color.black.opacity(0.32)
                        ProgressView()
                            .tint(.white)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: VesperRadius.card, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                startHold()
            }
        )
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Plays right away. Touch and hold for more options.")
        .accessibilityAction(named: "More options") {
            onHold()
        }
        .accessibilityAction(named: "Details") {
            onHold()
        }
    }

    private var accessibilityText: String {
        var parts = [entry.title.name]
        if let tag = entry.episodeTag, entry.next == nil {
            parts.append(tag)
        }
        parts.append(entry.resumeLabel)
        return parts.joined(separator: ", ")
    }

    private func startHold() {
        suppressNextTap = true
        onHold()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            suppressNextTap = false
        }
    }
}

#Preview("Continue Watching") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        let title = Title(
            tmdbID: 1,
            name: "Coffee Run",
            kind: .movie,
            backdropPath: nil,
            runtimeMinutes: 3
        )
        let progress = WatchProgress(
            profileID: UUID(),
            target: .title(titleID: title.id),
            positionSeconds: 127,
            durationSeconds: 180
        )
        ContinueWatchingRow(
            entries: [
                ContinueWatchingEntry(progress: progress, title: title, episodeTag: nil)
            ],
            startingID: nil,
            onPlay: { _ in },
            onHold: { _ in }
        )
        .padding(24)
    }
}
