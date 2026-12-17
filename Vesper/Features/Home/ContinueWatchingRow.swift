import SwiftUI

struct ContinueWatchingEntry: Identifiable, Hashable {
    let progress: WatchProgress
    let title: Title
    let episodeTag: String?

    var id: String { progress.id }
}

/// 16:9 horizontal shelf of unfinished Watch Progress for the active Profile.
struct ContinueWatchingRow: View {
    let entries: [ContinueWatchingEntry]
    let onSelect: (ContinueWatchingEntry) -> Void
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
                                onSelect(entry)
                            } label: {
                                card(for: entry)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    onRemove(entry)
                                } label: {
                                    Label("Remove from Watch Progress", systemImage: "trash")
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
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.5), radius: 6, x: 0, y: 2)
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
