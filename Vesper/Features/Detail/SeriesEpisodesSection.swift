import SwiftUI

/// Season dropdown chip and the Episode strip. Tapping an Episode plays it;
/// long pressing gives Play, Mark watched/unwatched, Download, and Choose
/// another stream. Marking one Episode never touches the whole series.
struct SeriesEpisodesSection: View {
    let title: Title
    let details: TitleDetails?
    let episodes: [Episode]
    let selectedSeason: Int?
    let isLoadingEpisodes: Bool
    let episodesError: String?
    let emptyMessage: String?
    let showsSettingsButton: Bool
    let watchProgress: [WatchProgress]
    let layout: VesperLayoutClass
    let onSelectSeason: (Int) -> Void
    let onPlayEpisode: (Episode) -> Void
    let onDownloadEpisode: (Episode) -> Void
    let onChooseStream: (Episode) -> Void
    let onMarkWatched: (Episode) -> Void
    let onMarkUnwatched: (Episode) -> Void
    let onRetry: () -> Void
    let onOpenSettings: () -> Void

    private var margin: CGFloat { layout.horizontalMargin }
    private var cardWidth: CGFloat { layout == .compact ? 264 : 300 }
    private var imageHeight: CGFloat { cardWidth * 9 / 16 }
    private var spacing: CGFloat { layout == .landscape ? 20 : 18 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            seasonChip
                .padding(.leading, margin)

            episodeContent
        }
    }

    // MARK: - Season chip

    private var seasonOptions: [SeasonSummary] {
        if let seasons = details?.seasons, !seasons.isEmpty {
            return seasons
        }
        if let count = title.numberOfSeasons, count > 0 {
            return (1...count).map { SeasonSummary(seasonNumber: $0, name: "Season \($0)") }
        }
        if let selected = selectedSeason {
            return [SeasonSummary(seasonNumber: selected, name: "Season \(selected)")]
        }
        return []
    }

    private var selectedSeasonName: String {
        let number = selectedSeason ?? seasonOptions.first?.seasonNumber ?? 1
        return seasonOptions.first(where: { $0.seasonNumber == number })?.name ?? "Season \(number)"
    }

    private var seasonChip: some View {
        Menu {
            ForEach(seasonOptions) { season in
                Button {
                    onSelectSeason(season.seasonNumber)
                } label: {
                    if season.seasonNumber == selectedSeason {
                        Label(season.name, systemImage: "checkmark")
                    } else {
                        Text(season.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedSeasonName)
                    .font(.system(size: 22, weight: .bold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(minHeight: VesperLayout.minTapTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Season")
        .accessibilityValue(selectedSeasonName)
        .accessibilityHint("Opens the season choices")
    }

    // MARK: - Episodes

    @ViewBuilder
    private var episodeContent: some View {
        if isLoadingEpisodes && episodes.isEmpty {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Loading Episodes…")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .padding(.leading, margin)
            .padding(.vertical, 24)
        } else if let episodesError {
            VesperMessageBanner(
                tone: .error,
                message: episodesError,
                actionTitle: "Retry",
                action: onRetry
            )
            .padding(.horizontal, margin)
            .padding(.top, 8)
        } else if episodes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if let emptyMessage {
                    Text(emptyMessage)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.72))
                }
                if showsSettingsButton {
                    Button {
                        onOpenSettings()
                    } label: {
                        Label("Add TMDB API Key in Settings", systemImage: "key.horizontal")
                    }
                    .buttonStyle(VesperGlassPillButtonStyle())
                }
            }
            .padding(.leading, margin)
            .padding(.vertical, 14)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(episodes) { episode in
                        episodeCard(episode)
                    }
                }
                .padding(.leading, margin)
                .padding(.trailing, margin)
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
    }

    private func progress(for episode: Episode) -> WatchProgress? {
        let target = WatchTarget.episode(
            titleID: title.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber
        )
        return watchProgress.first { $0.target == target }
    }

    private func episodeCard(_ episode: Episode) -> some View {
        let progress = progress(for: episode)
        let isWatched = progress?.isCompleted == true
        let isInProgress = progress.map { !$0.isCompleted && $0.positionSeconds > 0 } ?? false
        let footer = footerText(episode: episode, progress: progress)
        let overview = episode.overview.trimmingCharacters(in: .whitespacesAndNewlines)
        let accessibility = [
            "Episode \(episode.episodeNumber): \(episode.name)",
            overview.isEmpty ? nil : overview,
            isWatched ? "Watched" : footer
        ].compactMap { $0 }.joined(separator: ", ")

        return Button {
            onPlayEpisode(episode)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottom) {
                    VesperArtworkView(
                        url: TMDBImageURL.still(episode.stillPath, size: "w780"),
                        cornerRadius: 14,
                        placeholderIcon: "photo"
                    )
                    .frame(width: cardWidth, height: imageHeight)

                    if isInProgress, let progress {
                        VesperProgressBar(
                            value: progress.progressFraction,
                            tint: .white,
                            height: 4
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                }

                Text("\(episode.episodeNumber). \(episode.name)")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 11)

                if !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 14))
                        .lineSpacing(2)
                        .foregroundStyle(.white.opacity(0.70))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }

                if isWatched {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                        Text("Watched")
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.70))
                    .padding(.top, 6)
                } else if let footer {
                    Text(footer)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.70))
                        .padding(.top, 6)
                }
            }
            .frame(width: cardWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
        .accessibilityHint("Long press to mark watched, download or choose another stream")
        .contextMenu {
            Button {
                onPlayEpisode(episode)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            Button {
                if isWatched {
                    onMarkUnwatched(episode)
                } else {
                    onMarkWatched(episode)
                }
            } label: {
                Label(
                    isWatched ? "Mark unwatched" : "Mark watched",
                    systemImage: isWatched ? "circle" : "checkmark.circle"
                )
            }
            Button {
                onDownloadEpisode(episode)
            } label: {
                Label("Download", systemImage: "arrow.down.to.line")
            }
            Button {
                onChooseStream(episode)
            } label: {
                Label("Choose another stream", systemImage: "arrow.left.arrow.right")
            }
        }
    }

    private func footerText(episode: Episode, progress: WatchProgress?) -> String? {
        if let progress, !progress.isCompleted, progress.positionSeconds > 0 {
            if progress.durationSeconds > progress.positionSeconds {
                let remaining = progress.durationSeconds - progress.positionSeconds
                return "\(VesperFormat.durationText(remaining)) left"
            }
            return "Resume"
        }
        return StreamRowText.runtimeLongLabel(episode.runtimeMinutes)
    }
}
