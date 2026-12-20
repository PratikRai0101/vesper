import SwiftUI

struct ContinueWatchingEntry: Identifiable, Hashable {
    let progress: WatchProgress
    let title: Title
    let episodeTag: String?

    var id: String { progress.id }
}

/// The play symbol on a card that starts playback, or a spinner while its
/// Stream is being looked for.
struct CardPlayIcon: View {
    let isStarting: Bool

    var body: some View {
        if isStarting {
            ProgressView()
                .tint(.white)
                .frame(width: 28, height: 28)
                .background(.black.opacity(0.5), in: Circle())
        } else {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .shadow(color: .black.opacity(0.5), radius: 6, x: 0, y: 2)
        }
    }
}

/// 16:9 horizontal shelf of unfinished Watch Progress for the active Profile.
struct ContinueWatchingRow: View {
    let entries: [ContinueWatchingEntry]
    /// The entry whose Stream is being looked for.
    let startingID: String?
    let onPlay: (ContinueWatchingEntry) -> Void
    let onStartFromBeginning: (ContinueWatchingEntry) -> Void
    let onMarkWatched: (ContinueWatchingEntry) -> Void
    let onDetails: (ContinueWatchingEntry) -> Void
    let onRemove: (ContinueWatchingEntry) -> Void

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Continue Watching")
                        .font(VesperFont.section)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Spacer()
                    Text("\(entries.count) in progress")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(entries) { entry in
                            Button {
                                onPlay(entry)
                            } label: {
                                card(for: entry)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Plays right away. Touch and hold for more options.")
                            .contextMenu {
                                Button {
                                    onDetails(entry)
                                } label: {
                                    Label(
                                        entry.title.kind == .series ? "Go to Series" : "Go to Movie",
                                        systemImage: "info.circle"
                                    )
                                }
                                Button {
                                    onStartFromBeginning(entry)
                                } label: {
                                    Label("Start from Beginning", systemImage: "arrow.counterclockwise")
                                }
                                Button {
                                    onMarkWatched(entry)
                                } label: {
                                    Label("Mark as Watched", systemImage: "checkmark.circle")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    onRemove(entry)
                                } label: {
                                    Label("Remove from Continue Watching", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func card(for entry: ContinueWatchingEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                AsyncBackdropImage(path: entry.title.backdropPath, size: "w780", cornerRadius: 12)
                    .frame(width: 286)

                LinearGradient(
                    colors: [.clear, .black.opacity(0.82)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if let tag = entry.episodeTag {
                            VesperBadge(text: tag, tint: VesperTheme.accent, onArtwork: true)
                        }
                        Spacer()
                        CardPlayIcon(isStarting: startingID == entry.id)
                    }
                    Spacer(minLength: 18)
                    Text(resumeLabel(for: entry.progress))
                        .font(VesperFont.micro.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                    VesperProgressBar(value: entry.progress.progressFraction, height: 4)
                }
                .padding(11)
            }
            .frame(width: 286)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )

            Text(entry.title.name)
                .font(VesperFont.headline)
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(1)
        }
        .frame(width: 286, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func resumeLabel(for progress: WatchProgress) -> String {
        let position = VesperFormat.timecode(progress.positionSeconds)
        if progress.durationSeconds > 0 {
            return "\(position) / \(VesperFormat.timecode(progress.durationSeconds))"
        }
        return "Resume at \(position)"
    }
}
