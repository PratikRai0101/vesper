import SwiftUI

struct ContinueWatchingEntry: Identifiable, Hashable {
    let progress: WatchProgress
    let title: Title
    let episodeTag: String?

    var id: String { progress.id }

    var minutesLeft: Int? {
        guard progress.durationSeconds > 0 else { return nil }
        let remaining = progress.durationSeconds - progress.positionSeconds
        return max(1, Int((remaining / 60).rounded()))
    }

    var resumeLabel: String {
        if let minutesLeft { return "\(minutesLeft) min left" }
        return "Resume"
    }

    var imageURL: URL? {
        TMDBImageURL.backdrop(title.backdropPath, size: "w780")
            ?? TMDBImageURL.poster(title.posterPath, size: "w500")
    }
}

/// 16:9 horizontal shelf of unfinished Watch Progress for the active Profile.
struct ContinueWatchingRow: View {
    let entries: [ContinueWatchingEntry]
    /// The entry whose Stream is being looked for.
    let startingID: String?
    var cardWidth: CGFloat = 256
    let onPlay: (ContinueWatchingEntry) -> Void
    let onHold: (ContinueWatchingEntry) -> Void

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: "Continue Watching")

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(entries) { entry in
                            ContinueWatchingCard(
                                entry: entry,
                                width: cardWidth,
                                isStarting: startingID == entry.id,
                                onPlay: { onPlay(entry) },
                                onHold: { onHold(entry) }
                            )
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
                progress: entry.progress.progressFraction,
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
        if let tag = entry.episodeTag {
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
