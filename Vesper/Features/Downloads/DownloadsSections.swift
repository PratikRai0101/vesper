import SwiftUI

// MARK: - Three ready without internet

struct DownloadsReadySection: View {
    let picks: [DownloadReadyPick]
    let layout: VesperLayoutClass
    let onPlay: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: VesperThree.heading("Three ready without internet", count: picks.count))
            VesperWideCardRow(
                items: picks.map { pick in
                    VesperWideCardItem(
                        id: pick.id,
                        imageURL: pick.imageURL,
                        eyebrow: pick.eyebrow,
                        title: pick.displayTitle,
                        subtitle: pick.subtitle,
                        progress: pick.progress,
                        accessibilityLabel: pick.accessibilityLabel
                    )
                },
                layout: layout,
                imageAspectRatio: layout == .landscape ? 352.0 / 180.0 : 16.0 / 9.0
            ) { item in
                if let pick = picks.first(where: { $0.id == item.id }) {
                    onPlay(pick.downloadID)
                }
            }
        }
    }
}

// MARK: - On the way

struct DownloadsOnTheWaySection: View {
    let rows: [DownloadRowModel]
    let onToggle: (String) -> Void
    let onDelete: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VesperSectionHeading(title: "On the way")
                .padding(.bottom, 14)
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    DownloadsOnTheWayRow(
                        row: row,
                        onToggle: { onToggle(row.id) },
                        onDelete: { onDelete(row.id) }
                    )
                }
            }
        }
    }
}

/// One moving row: reads only its own `DownloadRowModel`, so speed and
/// progress ticks re-render this row alone.
struct DownloadsOnTheWayRow: View {
    let row: DownloadRowModel
    let onToggle: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VesperArtworkView(
                url: row.imageURL,
                cornerRadius: VesperRadius.thumb,
                placeholderIcon: "film"
            )
            .frame(width: 107, height: 60)

            VStack(alignment: .leading, spacing: 0) {
                Text(row.titleText)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(VesperTheme.textPrimary)
                    .lineLimit(1)

                Text(row.detailText)
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(
                        row.state == .failed
                            ? VesperTheme.danger
                            : VesperTheme.onDarkSecondary
                    )
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                    .padding(.bottom, 9)

                VesperProgressBar(value: row.progress, height: VesperLayout.progressHeight)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onToggle) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.12))
                    Image(systemName: row.isPausedOrFailed ? "play.fill" : "pause.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(row.isBusy)
            .opacity(row.isBusy ? 0.5 : 1)
            .accessibilityLabel(row.controlLabel)

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(row.isBusy)
            .accessibilityLabel("Stop downloading \(row.titleText)")
            .padding(.leading, -12)
            .padding(.trailing, -14)
        }
        .padding(.vertical, 14)
        .frame(minHeight: 88)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VesperTheme.divider)
                .frame(height: 1)
        }
    }
}

// MARK: - Finished Downloads, series grouped with their Episodes

struct DownloadsFinishedSection: View {
    let groups: [FinishedDownloadGroup]
    let onPlay: (DownloadItem) -> Void
    let onDelete: (DownloadItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Finished downloads")
            VStack(alignment: .leading, spacing: 24) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        if group.isSeries {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(group.titleName)
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(VesperTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(group.subtitle)
                                    .font(.system(size: 13).monospacedDigit())
                                    .foregroundStyle(VesperTheme.onDarkSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.bottom, 4)
                        }
                        ForEach(group.rows) { row in
                            DownloadsFinishedRow(
                                row: row,
                                onPlay: { onPlay(row.item) },
                                onDelete: { onDelete(row.item) }
                            )
                        }
                    }
                }
            }
        }
    }
}

struct DownloadsFinishedRow: View {
    let row: FinishedDownloadRow
    let onPlay: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            HStack(alignment: .center, spacing: 18) {
                VesperArtworkView(
                    url: row.imageURL,
                    cornerRadius: VesperRadius.thumb,
                    placeholderIcon: "film"
                )
                .frame(width: 107, height: 60)

                VStack(alignment: .leading, spacing: 4) {
                    Text(row.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(1)
                    Text(row.detail)
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundStyle(VesperTheme.onDarkSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onPlay)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Play offline", onPlay)

            Button(action: onPlay) {
                ZStack {
                    Circle().fill(Color.white.opacity(0.12))
                    Image(systemName: "play.fill")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(row.displayName) offline")

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete \(row.displayName)")
            .padding(.leading, -12)
            .padding(.trailing, -14)
        }
        .padding(.vertical, 12)
        .frame(minHeight: 76)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VesperTheme.divider)
                .frame(height: 1)
        }
    }
}

// MARK: - Space on this iPad

struct DownloadsSpaceSection: View {
    let space: DownloadSpaceSnapshot
    let layout: VesperLayoutClass
    let isClearing: Bool
    let onClearCache: () -> Void

    private var canClear: Bool {
        space.cacheBytes > 0 && !isClearing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VesperSectionHeading(title: "Space on this iPad")

            VesperStorageBar(
                segments: [
                    VesperStorageSegment(id: "downloads", fraction: space.downloadsFraction, color: .white),
                    VesperStorageSegment(id: "cache", fraction: space.cacheFraction, color: VesperTheme.accent)
                ],
                height: 12
            )
            .padding(.top, 20)
            .accessibilityLabel(
                "Storage: Downloads \(space.downloadsText), Stream cache \(space.cacheText), Free \(space.freeText)"
            )

            VStack(alignment: .leading, spacing: 16) {
                VesperStorageLegendRow(color: .white, title: "Downloads", value: space.downloadsText)
                VesperStorageLegendRow(color: VesperTheme.accent, title: "Stream cache", value: space.cacheText)
                VesperStorageLegendRow(
                    color: Color.white.opacity(0.3),
                    title: "Free",
                    value: space.freeText
                )
            }
            .padding(.top, 16)

            cacheFooter
        }
    }

    private var cacheNote: some View {
        Text("The cache makes streams start faster. Clearing it never touches your downloads.")
            .font(.system(size: 15))
            .lineSpacing(3)
            .foregroundStyle(VesperTheme.onDarkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var cacheFooter: some View {
        let button = Button(action: onClearCache) {
            Group {
                if isClearing {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("Clearing…")
                    }
                } else {
                    Text("Clear cache")
                }
            }
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .frame(minHeight: 48)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.16))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canClear)
        .opacity(canClear ? 1 : 0.45)
        .accessibilityLabel("Clear cache")

        if layout == .portrait {
            HStack(alignment: .center, spacing: 24) {
                cacheNote
                    .frame(maxWidth: 440, alignment: .leading)
                Spacer(minLength: 8)
                button
            }
            .padding(.top, 24)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                cacheNote
                button
            }
            .padding(.top, 22)
        }
    }
}

// MARK: - Empty Downloads page

struct DownloadsEmptyState: View {
    let layout: VesperLayoutClass
    let freeBytes: Int64?
    let suggestions: [DownloadSuggestion]
    let onSelect: (Title) -> Void

    private var topPadding: CGFloat {
        switch layout {
        case .landscape: return 150
        case .portrait: return 160
        case .compact: return 116
        }
    }

    private var sectionGap: CGFloat {
        switch layout {
        case .landscape: return 180
        case .portrait: return 106
        case .compact: return 64
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nothing on this iPad yet")
                .font(.system(size: layout == .compact ? 38 : 44, weight: .heavy))
                .tracking(-1.32)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(DownloadsDialogCopy.emptyMessage(freeBytes: freeBytes))
                .font(.system(size: 18))
                .lineSpacing(5)
                .foregroundStyle(Color.white.opacity(0.80))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
                .frame(
                    maxWidth: layout == .compact ? .infinity : (layout == .portrait ? 620 : 640),
                    alignment: .leading
                )

            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    VesperSectionHeading(title: VesperThree.heading("Three worth taking with you", count: suggestions.count))
                    VesperWideCardRow(
                        items: suggestions.map(\.cardItem),
                        layout: layout,
                        imageAspectRatio: 16.0 / 9.0
                    ) { item in
                        if let suggestion = suggestions.first(where: { $0.id == item.id }) {
                            onSelect(suggestion.title)
                        }
                    }
                }
                .padding(.top, sectionGap)
            }
        }
        .padding(.top, topPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
