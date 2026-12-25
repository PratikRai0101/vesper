import SwiftUI

enum StreamPickerPurpose: String, Hashable, Sendable {
    case play
    case download
}

struct StreamPickerContext: Identifiable, Hashable {
    let id = UUID()
    let title: Title
    let episode: Episode?
    let nextEpisode: Episode?
    let purpose: StreamPickerPurpose
    var initialMessage: String? = nil
    var fromBeginning = false
    /// Play was pressed and failed only because the VPN-only rule blocks
    /// every torrent; once the VPN is on it starts by itself.
    var resumesPlaybackOnVPN = false
}

struct PendingPlayback {
    let title: Title
    let episode: Episode?
    let nextEpisode: Episode?
    let stream: RankedStream
    let availableStreams: [RankedStream]
    var fromBeginning = false
}

private enum DownloadRowState: Equatable {
    case downloading
    case downloaded
}

/// Live Stream Picker: consumes `StreamAggregator.streams(...)` batches while
/// sources respond, ranks them through `StreamRanker`, and supports both
/// Tap to Play and explicit Download actions.
struct StreamPickerSheet: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    let context: StreamPickerContext
    let onPlay: (RankedStream, [RankedStream]) -> Void

    @State private var receivedStreams: [Stream] = []
    @State private var rankedStreams: [RankedStream] = []
    @State private var selectedFilter: StreamPickerFilter = .all
    @State private var isFinished = false
    @State private var searchGeneration = 0
    @State private var sourceStatuses: [SourceStatusChip] = []
    @State private var downloadStates: [String: DownloadRowState] = [:]
    @State private var downloadError: String?
    @State private var feedbackMessage: String?

    private var filteredStreams: [RankedStream] {
        selectedFilter.apply(to: rankedStreams)
    }

    private var playableCount: Int {
        rankedStreams.filter { $0.isAllowed }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let message = context.initialMessage, !message.isEmpty {
                        VesperMessageBanner(tone: .warning, message: message)
                    }
                    if let downloadError {
                        VesperMessageBanner(tone: .error, message: downloadError)
                    }
                    if let feedbackMessage {
                        VesperMessageBanner(tone: .success, message: feedbackMessage)
                    }
                    filterChips
                    if !sourceStatuses.isEmpty {
                        sourceStatusStrip
                    }

                    if filteredStreams.isEmpty {
                        if isFinished {
                            emptyState
                        } else {
                            loadingState
                        }
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(filteredStreams, id: \.stream.id) { ranked in
                                streamRow(ranked)
                            }
                        }
                        if !isFinished {
                            loadingFooter
                        } else {
                            Text("\(playableCount) of \(rankedStreams.count) Streams playable")
                                .font(VesperFont.caption)
                                .foregroundStyle(VesperTheme.textTertiary)
                                .padding(.top, 2)
                        }
                    }
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .background(VesperTheme.canvas.ignoresSafeArea())
            .navigationTitle(context.purpose == .download ? "Download Stream" : "Choose a Stream")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        retrySearch()
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                    .foregroundStyle(VesperTheme.accent)
                    .disabled(!isFinished)
                }
            }
            .task(id: searchGeneration) {
                await consumeStreams()
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(context.title.name)
                    .font(VesperFont.title)
                    .foregroundStyle(VesperTheme.textPrimary)
                    .lineLimit(2)
                if let episode = context.episode {
                    Text("S\(episode.seasonNumber) · E\(episode.episodeNumber) · \(episode.name)")
                        .font(VesperFont.callout)
                        .foregroundStyle(VesperTheme.textSecondary)
                        .lineLimit(2)
                }
                Text(
                    context.purpose == .download
                        ? "Choose a Stream to save for offline playback."
                        : "Streams appear live as each Addon and Plugin responds."
                )
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)
            }
            Spacer(minLength: 8)
            if !isFinished {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VesperTheme.accent)
                    Text("Live")
                        .font(VesperFont.micro)
                        .foregroundStyle(VesperTheme.accent)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(VesperTheme.accent.opacity(0.12), in: Capsule())
            } else {
                VesperBadge(
                    text: rankedStreams.isEmpty ? "Done" : "\(rankedStreams.count) found",
                    tint: VesperTheme.textSecondary
                )
            }
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(StreamPickerFilter.allCases) { filter in
                    VesperFilterChip(
                        title: filter.title,
                        count: filter.apply(to: rankedStreams).count,
                        isSelected: selectedFilter == filter
                    ) {
                        selectedFilter = filter
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .tint(VesperTheme.accent)
            Text("Searching Addons, Plugins, and Downloads…")
                .font(VesperFont.callout)
                .foregroundStyle(VesperTheme.textSecondary)
            if !receivedStreams.isEmpty {
                Text("Received \(receivedStreams.count) Streams so far")
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textTertiary)
            }
            if selectedFilter != .all {
                Button("Show All Streams") {
                    selectedFilter = .all
                }
                .buttonStyle(VesperSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var loadingFooter: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(VesperTheme.textSecondary)
            Text("Waiting for remaining sources…")
                .font(VesperFont.caption)
                .foregroundStyle(VesperTheme.textTertiary)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var emptyState: some View {
        if rankedStreams.isEmpty {
            VesperEmptyState(
                systemImage: "antenna.radiowaves.left.and.right.slash",
                title: "No Streams found",
                message: emptyDiagnosticMessage,
                actionTitle: "Retry Search",
                action: {
                    retrySearch()
                }
            )
        } else {
            VesperEmptyState(
                systemImage: "line.3.horizontal.decrease.circle",
                title: "No Streams match \(selectedFilter.title)",
                message: "\(rankedStreams.count) Streams were found overall. Switch the filter to All to see them.",
                actionTitle: "Show All",
                action: { selectedFilter = .all }
            )
        }
    }

    // MARK: - Stream row

    private func streamRow(_ ranked: RankedStream) -> some View {
        let stream = ranked.stream
        let blockedReason = ranked.guardDecision.blockReason
        let isLocal = ranked.isLocalDownload || StreamRanker.isLocalDownload(stream)
        let quality = displayQuality(stream)
        let hdr = stream.hdrFormat ?? StreamMetadataParser.parseHDRFormat(
            [stream.quality, stream.title].compactMap { $0 }.joined(separator: " ")
        )
        let codec = stream.codec ?? StreamMetadataParser.parseCodec(
            [stream.quality, stream.title].compactMap { $0 }.joined(separator: " ")
        )
        let audio = stream.audioFormat ?? StreamMetadataParser.parseAudioFormat(
            [stream.quality, stream.title].compactMap { $0 }.joined(separator: " ")
        )

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                handlePrimaryTap(ranked)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        if let quality {
                            VesperBadge(
                                text: quality,
                                tint: blockedReason == nil ? VesperTheme.accent : VesperTheme.textSecondary
                            )
                        }
                        if let hdr, !hdr.isEmpty {
                            VesperBadge(text: hdr, tint: VesperTheme.info)
                        }
                        if let codec, !codec.isEmpty {
                            VesperBadge(text: codec)
                        }
                        if let audio, !audio.isEmpty {
                            VesperBadge(text: audio)
                        }
                        Spacer(minLength: 4)
                        VesperBadge(
                            text: sourceLabel(for: stream),
                            systemImage: sourceIcon(for: stream),
                            tint: sourceTint(for: stream)
                        )
                    }

                    Text(streamDisplayTitle(stream))
                        .font(VesperFont.callout)
                        .foregroundStyle(
                            blockedReason == nil
                                ? VesperTheme.textPrimary
                                : VesperTheme.textSecondary
                        )
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 14) {
                        if stream.isTorrent, let seeders = stream.seeders {
                            metaItem(icon: "person.2.fill", text: "\(seeders) seeders")
                        }
                        if let size = stream.sizeBytes, size > 0 {
                            metaItem(icon: "internaldrive", text: VesperFormat.bytes(size))
                        }
                        if isLocal {
                            metaItem(icon: "checkmark.circle.fill", text: "On this iPad")
                        }
                        if ranked.opensWebPage {
                            metaItem(icon: "globe", text: "Web page, won't play")
                        }
                        Spacer(minLength: 0)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(blockedReason != nil)
            .opacity(blockedReason == nil ? 1 : 0.72)

            if let blockedReason {
                HStack(spacing: 7) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(blockReasonText(blockedReason))
                        .font(VesperFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(VesperTheme.warning)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(VesperTheme.warning.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(VesperTheme.warning.opacity(0.28), lineWidth: 1)
                )
            } else {
                HStack(spacing: 10) {
                    Button {
                        play(ranked)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(
                        VesperSecondaryButtonStyle(
                            tint: context.purpose == .play ? VesperTheme.accent : VesperTheme.textPrimary
                        )
                    )

                    if isLocal {
                        Label("Downloaded", systemImage: "checkmark.circle.fill")
                            .font(VesperFont.callout)
                            .foregroundStyle(VesperTheme.success)
                    } else if let state = downloadStates[stream.id] {
                        switch state {
                        case .downloading:
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small).tint(VesperTheme.textSecondary)
                                Text("Adding…")
                                    .font(VesperFont.caption)
                                    .foregroundStyle(VesperTheme.textSecondary)
                            }
                        case .downloaded:
                            Label("In Downloads", systemImage: "checkmark.circle.fill")
                                .font(VesperFont.callout)
                                .foregroundStyle(VesperTheme.success)
                        }
                    } else {
                        Button {
                            download(ranked)
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(
                            VesperSecondaryButtonStyle(
                                tint: context.purpose == .download ? VesperTheme.accent : VesperTheme.textPrimary
                            )
                        )
                    }

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .fill(VesperTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                .strokeBorder(VesperTheme.border, lineWidth: 1)
        )
    }

    private func metaItem(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(VesperFont.caption.monospacedDigit())
        }
        .foregroundStyle(VesperTheme.textSecondary)
    }

    // MARK: - Stream labels

    private func displayQuality(_ stream: Stream) -> String? {
        let raw = stream.quality
            ?? StreamMetadataParser.parseQuality(
                [stream.title].compactMap { $0 }.joined(separator: " ")
            )
        guard let raw, !raw.isEmpty else { return nil }
        let lowered = raw.lowercased()
        if lowered.contains("2160") || lowered.contains("4k") || lowered.contains("uhd") {
            return "4K"
        }
        return raw
    }

    private func streamDisplayTitle(_ stream: Stream) -> String {
        if let title = stream.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if stream.isTorrent {
            let hash = stream.sourceInfoHashHint
            return hash.isEmpty ? "P2P Stream" : "P2P Stream · \(hash.prefix(12))"
        }
        if case .direct(let url) = stream.source {
            return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
        }
        return "Stream"
    }

    private func sourceLabel(for stream: Stream) -> String {
        if stream.id.hasPrefix("download:")
            || stream.providerID?.hasPrefix("download:") == true
            || StreamRanker.isLocalDownload(stream) {
            return "Download"
        }
        if let providerID = stream.providerID {
            if let addon = container.profileManager.addons.first(where: { $0.id == providerID }) {
                return addon.name
            }
            if let plugin = container.profileManager.plugins.first(where: { $0.id == providerID }) {
                return plugin.name
            }
        }
        switch stream.providerKind {
        case .plugin: return "Plugin"
        case .addon: return "Addon"
        case nil: return stream.isTorrent ? "P2P" : "Direct"
        }
    }

    private func sourceIcon(for stream: Stream) -> String {
        if stream.id.hasPrefix("download:")
            || stream.providerID?.hasPrefix("download:") == true
            || StreamRanker.isLocalDownload(stream) {
            return "arrow.down.circle.fill"
        }
        switch stream.providerKind {
        case .plugin: return "chevron.left.forwardslash.chevron.right"
        case .addon: return "square.stack.3d.up.fill"
        case nil: return stream.isTorrent ? "arrow.triangle.2.circlepath" : "globe"
        }
    }

    private func sourceTint(for stream: Stream) -> Color {
        if stream.id.hasPrefix("download:")
            || stream.providerID?.hasPrefix("download:") == true
            || StreamRanker.isLocalDownload(stream) {
            return VesperTheme.success
        }
        switch stream.providerKind {
        case .plugin: return VesperTheme.info
        case .addon: return VesperTheme.accent
        case nil: return VesperTheme.textSecondary
        }
    }

    private func blockReasonText(_ reason: P2PGuardBlockReason) -> String {
        switch reason {
        case .vpnRequired:
            return "Blocked by VPN-only P2P Lock. Connect a VPN or adjust P2P Safety in Settings."
        case .wifiRequired:
            return "Blocked by Wi-Fi-only P2P. Connect to Wi-Fi or adjust P2P Safety in Settings."
        }
    }

    // MARK: - Live aggregation

    private var emptyDiagnosticMessage: String {
        let timedOutNames = sourceStatuses.compactMap { chip -> String? in
            if case .timedOut = chip.outcome { return chip.name }
            return nil
        }
        let failedNames = sourceStatuses.compactMap { chip -> String? in
            if case .failed = chip.outcome { return chip.name }
            return nil
        }
        if !timedOutNames.isEmpty {
            return "Timed out waiting for \(timedOutNames.joined(separator: ", ")). Tap Retry Search to try again."
        }
        if !failedNames.isEmpty {
            return "\(failedNames.joined(separator: ", ")) failed to respond. Tap Retry Search or check your connection."
        }
        return "None of your enabled Addons, Plugins, or Downloads returned a Stream for this \(context.episode == nil ? "Title" : "Episode"). Install an Addon or Plugin Repository in Sources."
    }

    private var sourceStatusStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sourceStatuses) { chip in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(chip.tint)
                            .frame(width: 6, height: 6)
                        Text(chip.label)
                            .font(VesperFont.micro)
                            .foregroundStyle(VesperTheme.textSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(VesperTheme.surface, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(VesperTheme.border, lineWidth: 1)
                    )
                }
            }
        }
    }

    private func retrySearch() {
        receivedStreams = []
        rankedStreams = []
        sourceStatuses = []
        isFinished = false
        downloadError = nil
        feedbackMessage = nil
        searchGeneration += 1
    }

    private func consumeStreams() async {
        isFinished = false
        sourceStatuses = []
        let aggregator = container.streamAggregator
        let title = context.title
        let episode = context.episode

        for await batch in aggregator.streams(for: title, episode: episode) {
            guard !Task.isCancelled else { return }
            if !batch.streams.isEmpty {
                receivedStreams.append(contentsOf: batch.streams)
                rankedStreams = container.rankStreams(receivedStreams)
            }
            if let outcome = batch.outcome, let name = batch.sourceName {
                let chipID: String
                switch batch.source {
                case .addon(let id): chipID = "addon:\(id)"
                case .plugin(let id): chipID = "plugin:\(id)"
                case .localDownload: chipID = "local"
                case .completion: chipID = "completion"
                }
                let chip = SourceStatusChip(id: chipID, name: name, outcome: outcome)
                if let existingIndex = sourceStatuses.firstIndex(where: { $0.id == chipID }) {
                    sourceStatuses[existingIndex] = chip
                } else {
                    sourceStatuses.append(chip)
                }
            }
            if batch.isFinal {
                isFinished = true
            }
        }
        if !Task.isCancelled {
            isFinished = true
        }
    }

    // MARK: - Actions

    private func handlePrimaryTap(_ ranked: RankedStream) {
        guard ranked.isAllowed else { return }
        if context.purpose == .play {
            play(ranked)
        } else {
            download(ranked)
        }
    }

    private func play(_ ranked: RankedStream) {
        guard ranked.isAllowed else { return }
        onPlay(ranked, rankedStreams)
        dismiss()
    }

    private func download(_ ranked: RankedStream) {
        guard ranked.isAllowed else { return }
        let stream = ranked.stream
        if ranked.isLocalDownload || StreamRanker.isLocalDownload(stream) { return }
        if downloadStates[stream.id] != nil { return }

        downloadStates[stream.id] = .downloading
        downloadError = nil
        feedbackMessage = nil

        Task {
            do {
                let item = try await container.download(
                    stream: stream,
                    title: context.title,
                    episode: context.episode
                )
                downloadStates[stream.id] = .downloaded
                if item.state == .completed {
                    feedbackMessage = "Already in Downloads: \(item.displayName)"
                } else if item.state == .queued, let reason = item.waitingReason {
                    feedbackMessage = "Download queued: \(item.displayName) — \(reason)"
                } else if item.state == .queued {
                    feedbackMessage = "Download queued: \(item.displayName)"
                } else {
                    feedbackMessage = "Download started: \(item.displayName)"
                }
            } catch {
                downloadStates[stream.id] = nil
                downloadError = error.localizedDescription
            }
        }
    }
}

private struct SourceStatusChip: Identifiable, Equatable {
    let id: String
    let name: String
    let outcome: StreamSourceOutcome

    var label: String {
        switch outcome {
        case .loaded(let count):
            return "\(name) · \(count)"
        case .timedOut:
            return "\(name) · Timed out"
        case .failed:
            return "\(name) · Failed"
        }
    }

    var tint: Color {
        switch outcome {
        case .loaded(let count):
            return count > 0 ? VesperTheme.success : VesperTheme.textTertiary
        case .timedOut:
            return VesperTheme.warning
        case .failed:
            return VesperTheme.danger
        }
    }
}

private extension Stream {
    var sourceInfoHashHint: String {
        if case .torrent(_, let infoHash, _, let fileName) = source {
            return infoHash ?? fileName ?? ""
        }
        return ""
    }
}
