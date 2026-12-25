import SwiftUI

/// F-Hold long-press menu for a Continue Watching card: the preview card and
/// its actions, over the blurred Home page.
struct HomeHoldMenuView: View {
    let entry: ContinueWatchingEntry
    let layout: VesperLayoutClass
    let onDismiss: () -> Void
    let onDetails: () -> Void
    let onStartFromBeginning: () -> Void
    let onChooseAnotherStream: () -> Void
    let onMarkWatched: () -> Void
    let onRemove: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.30)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }

                if layout == .compact {
                    VStack(spacing: 22) {
                        previewCard
                            .frame(maxWidth: min(300, proxy.size.width - 48))
                        menu
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                } else {
                    HStack(alignment: .top, spacing: 24) {
                        previewCard
                            .padding(.top, 66)
                        menu
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(y: 16)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
    }

    // MARK: - Preview card

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                VesperArtworkView(
                    url: entry.imageURL,
                    cornerRadius: 18,
                    placeholderIcon: "photo"
                )
                .aspectRatio(VesperTheme.backdropAspectRatio, contentMode: .fit)

                if entry.progress.progressFraction > 0 {
                    VesperProgressBar(
                        value: entry.progress.progressFraction,
                        height: VesperLayout.progressHeight
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.6), radius: 24, x: 0, y: 12)

            Text(entry.title.name)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .padding(.top, 14)

            Text(entry.resumeLabel)
                .font(.system(size: 15))
                .foregroundStyle(VesperTheme.textSecondary)
                .padding(.top, 3)
        }
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title.name), \(entry.resumeLabel)")
    }

    // MARK: - Menu

    private var menu: some View {
        VStack(spacing: 0) {
            menuRow("Details", systemImage: "info.circle", action: onDetails)
            if entry.next == nil {
                menuRow("Start from the beginning", systemImage: "arrow.counterclockwise", action: onStartFromBeginning)
            }
            menuRow("Choose another stream", systemImage: "arrow.left.arrow.right", action: onChooseAnotherStream)
            menuRow("Mark as watched", systemImage: "checkmark", action: onMarkWatched)
            menuRow("Remove from this row", systemImage: "trash", destructive: true, action: onRemove)
        }
        .frame(width: 330)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(VesperTheme.menuFill)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 35, x: 0, y: 24)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Options for \(entry.title.name)")
    }

    private func menuRow(
        _ title: String,
        systemImage: String? = nil,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(destructive ? VesperTheme.danger : Color.white)
                Spacer(minLength: 0)
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(destructive ? VesperTheme.danger : Color.white)
                }
            }
            .padding(.horizontal, 20)
            .frame(height: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .overlay(alignment: .top) {
            if !isFirstRow(title) {
                Rectangle()
                    .fill(Color.white.opacity(0.12))
                    .frame(height: 1)
                    .padding(.horizontal, 20)
            }
        }
    }

    private func isFirstRow(_ title: String) -> Bool {
        title == "Details"
    }
}

#Preview("Hold menu") {
    let title = Title(
        tmdbID: 1,
        name: "Sintel",
        kind: .movie,
        backdropPath: nil,
        runtimeMinutes: 15
    )
    let progress = WatchProgress(
        profileID: UUID(),
        target: .title(titleID: title.id),
        positionSeconds: 360,
        durationSeconds: 900
    )
    let entry = ContinueWatchingEntry(progress: progress, title: title, episodeTag: nil)
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        HomeHoldMenuView(
            entry: entry,
            layout: .landscape,
            onDismiss: {},
            onDetails: {},
            onStartFromBeginning: {},
            onChooseAnotherStream: {},
            onMarkWatched: {},
            onRemove: {}
        )
    }
    .frame(width: 1194, height: 834)
}
