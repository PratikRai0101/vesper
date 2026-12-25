import SwiftUI

struct DownloadsView: View {
    @Environment(AppContainer.self) private var container

    @State private var pendingDeleteDownload: DownloadItem?
    @State private var showClearCacheConfirmation = false
    @State private var actionError: String?
    @State private var actionMessage: String?
    @State private var busyDownloadIDs: Set<String> = []
    @State private var isClearingCache = false

    var body: some View {
        let downloads = container.downloadManager.downloads.sorted {
            $0.createdAt > $1.createdAt
        }
        let cacheEntries = container.profileManager.streamCache.sorted {
            $0.lastAccessedAt > $1.lastAccessedAt
        }
        let cacheBytes = container.streamCacheManager.totalCacheBytes()
        let cacheLimit = container.profileManager.settings.streamCacheLimitBytes
        let keepAlive = container.backgroundKeepAlive

        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let actionError {
                    VesperMessageBanner(
                        tone: .error,
                        message: actionError,
                        actionTitle: "Dismiss",
                        action: { self.actionError = nil }
                    )
                }
                if let actionMessage {
                    VesperMessageBanner(
                        tone: .success,
                        message: actionMessage,
                        actionTitle: "Dismiss",
                        action: { self.actionMessage = nil }
                    )
                }

                downloadsSection(downloads: downloads, keepAlive: keepAlive)
                streamCacheSection(
                    entries: cacheEntries,
                    totalBytes: cacheBytes,
                    limitBytes: cacheLimit
                )
            }
            .padding(24)
        }
        .scrollIndicators(.hidden)
        .background(VesperTheme.canvas.ignoresSafeArea())
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await container.downloadManager.refresh()
        }
        .confirmationDialog(
            "Delete Download?",
            isPresented: Binding(
                get: { pendingDeleteDownload != nil },
                set: { if !$0 { pendingDeleteDownload = nil } }
            ),
            presenting: pendingDeleteDownload
        ) { item in
            Button("Delete Download", role: .destructive) {
                deleteDownload(item)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("This removes \(item.displayName) and its local video file from this iPad.")
        }
        .confirmationDialog(
            "Clear Stream Cache?",
            isPresented: $showClearCacheConfirmation
        ) {
            Button("Clear Stream Cache", role: .destructive) {
                clearStreamCache()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes temporary cached torrent data. Persistent Downloads are never touched.")
        }
    }

    // MARK: - Persistent Downloads

    private func downloadsSection(
        downloads: [DownloadItem],
        keepAlive: BackgroundDownloadKeepAlive
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text("Downloads")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                Spacer(minLength: 8)
                keepAlivePill(keepAlive)
            }

            Text("A Download is a Title or Episode explicitly saved for offline playback. Downloads never auto-evict and play directly from local storage.")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if downloads.isEmpty {
                VesperEmptyState(
                    systemImage: "arrow.down.circle",
                    title: "No Downloads yet",
                    message: "Open a Title or Episode, choose a Stream, and tap Download to save it for offline playback."
                )
                .background(
                    RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                        .fill(VesperTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                        .strokeBorder(VesperTheme.border, lineWidth: 1)
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(downloads) { item in
                        downloadRow(item)
                    }
                }
            }
        }
    }

    private func keepAlivePill(_ keepAlive: BackgroundDownloadKeepAlive) -> some View {
        let presentation: (text: String, icon: String, tint: Color)
        if keepAlive.isActive {
            presentation = ("Keep-Alive Active", "bolt.fill", VesperTheme.success)
        } else if keepAlive.isEnabled
                    && keepAlive.hasActiveDownloads
                    && keepAlive.isSuspendedForVideoPlayback {
            presentation = ("Paused for Playback", "pause.circle.fill", VesperTheme.warning)
        } else if !keepAlive.isEnabled {
            presentation = ("Keep-Alive Off", "bolt.slash", VesperTheme.textSecondary)
        } else if keepAlive.lastErrorMessage != nil {
            presentation = ("Keep-Alive Error", "exclamationmark.triangle.fill", VesperTheme.danger)
        } else {
            presentation = ("Keep-Alive Idle", "bolt", VesperTheme.textSecondary)
        }
        return VesperBadge(
            text: presentation.text,
            systemImage: presentation.icon,
            tint: presentation.tint
        )
    }

    private func downloadRow(_ item: DownloadItem) -> some View {
        let stats = container.downloadManager.liveTransferStats[item.id]
        let localURL = container.downloadManager.localPlaybackURL(
            titleID: item.titleID,
            episodeID: item.episodeID
        )
        let isBusy = busyDownloadIDs.contains(item.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.displayName)
                        .font(VesperFont.headline)
                        .foregroundStyle(VesperTheme.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 8) {
                        stateBadge(item.state)
                        Text(progressDetail(item))
                            .font(VesperFont.caption.monospacedDigit())
                            .foregroundStyle(VesperTheme.textSecondary)
                    }
                }

                Spacer(minLength: 8)

                if item.state == .downloading, let stats {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(VesperFormat.speed(stats.downloadSpeedBps))
                            .font(VesperFont.caption.monospacedDigit())
                            .foregroundStyle(VesperTheme.accent)
                        if stats.livePeers > 0 {
                            Text("\(stats.livePeers) peers")
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textTertiary)
                        }
                    }
                }
            }

            if item.state != .completed {
                VesperProgressBar(
                    value: item.progressFraction,
                    tint: item.state == .failed ? VesperTheme.danger : VesperTheme.accent,
                    height: 5
                )
            }

            if let error = item.errorMessage, item.state == .failed {
                Text(error)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if item.state == .queued, let reason = item.waitingReason {
                Text(reason)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                if item.state == .completed {
                    if localURL != nil {
                        Button {
                            playOffline(item)
                        } label: {
                            Label("Play Offline", systemImage: "play.fill")
                        }
                        .buttonStyle(VesperPrimaryButtonStyle())
                        .disabled(isBusy)
                    } else {
                        Text("Local video file is missing")
                            .font(VesperFont.caption)
                            .foregroundStyle(VesperTheme.danger)
                    }
                }

                if item.state == .downloading || item.state == .queued {
                    Button {
                        pause(item)
                    } label: {
                        Label("Pause", systemImage: "pause.fill")
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                    .disabled(isBusy)
                } else if item.state == .paused || item.state == .failed {
                    Button {
                        resume(item)
                    } label: {
                        Label(item.state == .failed ? "Retry" : "Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())
                    .disabled(isBusy)
                }

                Spacer(minLength: 4)

                Button {
                    pendingDeleteDownload = item
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(VesperDestructiveButtonStyle())
                .disabled(isBusy)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private func stateBadge(_ state: DownloadState) -> some View {
        let text: String
        let tint: Color
        switch state {
        case .queued:
            text = "Queued"
            tint = VesperTheme.textSecondary
        case .downloading:
            text = "Downloading"
            tint = VesperTheme.info
        case .paused:
            text = "Paused"
            tint = VesperTheme.warning
        case .completed:
            text = "Completed"
            tint = VesperTheme.success
        case .failed:
            text = "Failed"
            tint = VesperTheme.danger
        }
        return VesperBadge(text: text, tint: tint)
    }

    private func progressDetail(_ item: DownloadItem) -> String {
        if item.state == .completed {
            return item.totalBytes > 0 ? VesperFormat.bytes(item.totalBytes) : "Saved offline"
        }
        if item.totalBytes > 0 {
            let percent = Int((item.progressFraction * 100).rounded())
            return "\(VesperFormat.bytes(item.downloadedBytes)) of \(VesperFormat.bytes(item.totalBytes)) · \(percent)%"
        }
        return VesperFormat.bytes(item.downloadedBytes)
    }

    // MARK: - Stream Cache

    private func streamCacheSection(
        entries: [StreamCacheEntry],
        totalBytes: Int64,
        limitBytes: Int64
    ) -> some View {
        let fraction: Double = limitBytes > 0
            ? min(1, Double(totalBytes) / Double(limitBytes))
            : 0
        let overLimit = limitBytes > 0 && totalBytes > limitBytes

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Stream Cache")
                    .font(VesperFont.section)
                    .foregroundStyle(VesperTheme.textPrimary)
                Spacer(minLength: 8)
                Text("\(VesperFormat.bytes(totalBytes)) of \(VesperFormat.bytes(limitBytes))")
                    .font(VesperFont.caption.monospacedDigit())
                    .foregroundStyle(overLimit ? VesperTheme.warning : VesperTheme.textSecondary)
            }

            Text("Stream Cache is temporary torrent data kept to speed up playback and resumption. It auto-evicts at the size cap set in Settings and never contains Downloads.")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            VesperProgressBar(
                value: fraction,
                tint: overLimit ? VesperTheme.warning : VesperTheme.accent,
                height: 6
            )

            HStack {
                Text(entries.isEmpty ? "No cached Stream data" : "\(entries.count) cached \(entries.count == 1 ? "entry" : "entries")")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
                Spacer()
                Button {
                    showClearCacheConfirmation = true
                } label: {
                    if isClearingCache {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).tint(VesperTheme.danger)
                            Text("Clearing…")
                        }
                    } else {
                        Label("Clear Stream Cache", systemImage: "trash")
                    }
                }
                .buttonStyle(VesperDestructiveButtonStyle())
                .disabled(entries.isEmpty || isClearingCache)
            }

            if !entries.isEmpty {
                LazyVStack(spacing: 8) {
                    ForEach(entries) { entry in
                        cacheRow(entry)
                    }
                }
            }
        }
    }

    private func cacheRow(_ entry: StreamCacheEntry) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(VesperTheme.surfaceElevated)
                Image(systemName: "internaldrive")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(VesperTheme.textSecondary)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.fileName)
                    .font(VesperFont.callout)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .lineLimit(1)
                Text(cacheSubtitle(entry))
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(VesperFormat.bytes(entry.sizeBytes))
                .font(VesperFont.caption.monospacedDigit())
                .foregroundStyle(VesperTheme.textSecondary)

            Button {
                removeCacheEntry(entry)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(VesperIconButtonStyle(tint: VesperTheme.danger))
            .accessibilityLabel("Delete cached \(entry.fileName)")
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private func cacheSubtitle(_ entry: StreamCacheEntry) -> String {
        var parts = [entry.titleID]
        if let episodeID = entry.episodeID, !episodeID.isEmpty {
            parts.append(episodeID)
        }
        parts.append("Used \(VesperFormat.relativeDate(entry.lastAccessedAt))")
        return parts.joined(separator: " · ")
    }

    // MARK: - Actions

    private func playOffline(_ item: DownloadItem) {
        busyDownloadIDs.insert(item.id)
        Task {
            let started = await container.playOfflineDownload(item)
            busyDownloadIDs.remove(item.id)
            if !started {
                actionError = "Could not find the local video file for \(item.displayName)."
            }
        }
    }

    private func pause(_ item: DownloadItem) {
        busyDownloadIDs.insert(item.id)
        actionError = nil
        Task {
            defer { busyDownloadIDs.remove(item.id) }
            do {
                try await container.downloadManager.pause(id: item.id)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func resume(_ item: DownloadItem) {
        busyDownloadIDs.insert(item.id)
        actionError = nil
        Task {
            defer { busyDownloadIDs.remove(item.id) }
            do {
                try await container.downloadManager.resume(id: item.id)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func deleteDownload(_ item: DownloadItem) {
        pendingDeleteDownload = nil
        busyDownloadIDs.insert(item.id)
        actionError = nil
        Task {
            defer { busyDownloadIDs.remove(item.id) }
            do {
                try await container.downloadManager.delete(id: item.id)
                actionMessage = "Deleted Download: \(item.displayName)"
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func removeCacheEntry(_ entry: StreamCacheEntry) {
        actionError = nil
        Task {
            await container.removeStreamCacheEntry(id: entry.id)
        }
    }

    private func clearStreamCache() {
        isClearingCache = true
        actionError = nil
        Task {
            await container.clearStreamCache()
            isClearingCache = false
            actionMessage = "Stream Cache cleared. Downloads were not touched."
        }
    }
}
