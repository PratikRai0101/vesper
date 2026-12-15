import SwiftUI

/// Reusable horizontal poster shelf for TMDB Title rows.
struct PosterShelfRow: View {
    let title: String
    let titles: [Title]
    let onSelect: (Title) -> Void

    var body: some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(titles) { item in
                            Button {
                                onSelect(item)
                            } label: {
                                TitlePosterCard(title: item, width: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}

// MARK: - Stremio Catalog shelves

struct StremioShelf: Identifiable, Hashable {
    let id: String
    let addonName: String
    let catalogName: String
    let type: String
    let items: [StremioMetaPreview]

    var title: String {
        "\(addonName) · \(catalogName)"
    }
}

/// A horizontal shelf backed by a Stremio Catalog Addon.
struct StremioCatalogShelfRow: View {
    let shelf: StremioShelf
    let resolvingPreviewID: String?
    let onSelect: (StremioMetaPreview) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(shelf.title)
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .lineLimit(1)
                Text(shelf.type == "movie" ? "Movies" : "Series")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(shelf.items) { item in
                        Button {
                            onSelect(item)
                        } label: {
                            previewCard(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func previewCard(_ item: StremioMetaPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                AsyncPosterImage(url: item.poster, cornerRadius: 12)
                if resolvingPreviewID == item.id {
                    ZStack {
                        Color.black.opacity(0.55)
                        ProgressView().tint(.white)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                if let rating = item.imdbRating, rating > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(String(format: "%.1f", rating))
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }

            Text(item.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let release = item.releaseInfo, !release.isEmpty {
                Text(release)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(width: 150, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Local Downloads shelf

/// Horizontal shelf of completed persistent Downloads for offline playback.
struct DownloadShelfRow: View {
    let downloads: [DownloadItem]
    let onPlay: (DownloadItem) -> Void

    var body: some View {
        if !downloads.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloads")
                        .font(VesperFont.section)
                        .foregroundStyle(VesperTheme.textPrimary)
                    Spacer()
                    Text("Available offline")
                        .font(VesperFont.caption)
                        .foregroundStyle(VesperTheme.textTertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(downloads) { item in
                            Button {
                                onPlay(item)
                            } label: {
                                downloadCard(item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func downloadCard(_ item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [VesperTheme.surfaceElevated, VesperTheme.surface],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .aspectRatio(VesperTheme.backdropAspectRatio, contentMode: .fit)
                Image(systemName: "film.stack")
                    .font(.system(size: 30, weight: .thin))
                    .foregroundStyle(VesperTheme.textTertiary.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(10)
            }
            .frame(width: 236)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )

            Text(item.displayName)
                .font(VesperFont.callout)
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(item.totalBytes > 0 ? VesperFormat.bytes(item.totalBytes) : "Downloaded")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textSecondary)
        }
        .frame(width: 236, alignment: .leading)
        .contentShape(Rectangle())
    }
}
