import SwiftUI

private enum StreamDownloadRowState: Equatable {
    case downloading
    case downloaded
}

/// N-Streams / P-Streams panel: the three top choices, the "All N streams"
/// header with the live "Still checking" count, the filter chips and every
/// Stream row. Presented over the dimmed page by `StreamPickerOverlay`.
struct StreamsSheetView: View {
    let context: StreamPickerContext
    let loader: TitleStreamsLoader
    let layout: VesperLayoutClass
    let onClose: () -> Void
    let onPlay: (RankedStream, [RankedStream]) -> Void

    @Environment(AppContainer.self) private var container
    @State private var selectedFilter: StreamPickerFilter = .all
    @State private var downloadStates: [String: StreamDownloadRowState] = [:]
    @State private var downloadError: String?
    @State private var downloadFeedback: String?

    /// Downloads only offer Streams whose source allows saving them.
    private var availableRanked: [RankedStream] {
        context.purpose == .download
            ? loader.ranked.filter { $0.stream.allowsDownload }
            : loader.ranked
    }

    private var filteredStreams: [RankedStream] {
        selectedFilter.apply(to: availableRanked)
    }

    private var remembered: RememberedStream? {
        container.profileManager.rememberedStream(for: context.title, episode: context.episode)
    }

    private var topChoices: [StreamTopChoice] {
        StreamTopThree.choose(
            from: availableRanked,
            remembered: remembered,
            episodeID: context.episode?.id
        )
    }

    private var horizontalPadding: CGFloat {
        layout == .compact ? 20 : 32
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let message = context.initialMessage, !message.isEmpty {
                    VesperMessageBanner(tone: .warning, message: message)
                        .padding(.top, 16)
                }
                if let downloadError {
                    VesperMessageBanner(
                        tone: .error,
                        message: downloadError,
                        actionTitle: "Dismiss",
                        action: { self.downloadError = nil }
                    )
                    .padding(.top, 16)
                }
                if let downloadFeedback {
                    VesperMessageBanner(
                        tone: .success,
                        message: downloadFeedback,
                        actionTitle: "Dismiss",
                        action: { self.downloadFeedback = nil }
                    )
                    .padding(.top, 16)
                }

                if !topChoices.isEmpty {
                    topChoicesRow
                        .padding(.top, 22)
                }

                if context.episode != nil {
                    Text("The next episodes use the one you pick.")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.top, 16)
                }

                allStreamsHeader
                    .padding(.top, context.episode != nil ? 30 : 26)
                    .padding(.bottom, 14)

                chipRow
                    .padding(.bottom, 16)

                listContent
                    .padding(.bottom, 40)
            }
            .padding(.top, 28)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(context.purpose == .download ? "Choose a stream to download" : "Choose a stream")
                    .font(.system(size: layout == .compact ? 24 : 28, weight: .heavy))
                    .tracking(-0.56)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(StreamEmptyCopy.subtitle(title: context.title, episode: context.episode))
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VesperRoundIconButton(
                systemImage: "xmark",
                accessibilityLabel: "Close",
                size: VesperLayout.backButtonSize,
                fill: .subtle,
                iconSize: 20,
                iconWeight: .bold,
                action: onClose
            )
        }
    }

    // MARK: - Top three

    @ViewBuilder
    private var topChoicesRow: some View {
        if layout == .compact {
            VStack(spacing: 12) {
                ForEach(Array(topChoices.enumerated()), id: \.element.ranked.stream.id) { index, choice in
                    choiceCard(choice, isPrimary: index == 0)
                }
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                ForEach(Array(topChoices.enumerated()), id: \.element.ranked.stream.id) { index, choice in
                    choiceCard(choice, isPrimary: index == 0)
                        .frame(maxWidth: 420)
                }
            }
        }
    }

    private func choiceCard(_ choice: StreamTopChoice, isPrimary: Bool) -> some View {
        let stream = choice.ranked.stream
        let quality = StreamRowText.topQualityLabel(stream)
        let way = StreamRowText.wayLabel(for: choice.ranked)
        let size = StreamRowText.sizeLabel(stream.sizeBytes)
        let titleColor = isPrimary ? Color.black.opacity(0.68) : Color.white.opacity(0.72)
        let bodyColor = isPrimary ? Color.black.opacity(0.76) : Color.white.opacity(0.86)
        let accessibility = [choice.title, quality, way, size].compactMap { $0 }.joined(separator: ", ")

        return Button {
            handleTap(choice.ranked)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(choice.title)
                    .font(.system(size: 15))
                    .foregroundStyle(titleColor)
                Text(quality)
                    .font(.system(size: 30, weight: .heavy))
                    .tracking(-0.6)
                    .foregroundStyle(isPrimary ? Color.black : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.top, 6)
                Text(way)
                    .font(.system(size: 15))
                    .foregroundStyle(bodyColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 8)
                if let size {
                    Text(size)
                        .font(.system(size: 15))
                        .foregroundStyle(bodyColor)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 20)
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isPrimary ? Color.white : Color.white.opacity(0.10))
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility)
        .accessibilityHint(context.purpose == .download ? "Downloads this stream" : "Plays this stream")
    }

    // MARK: - All streams

    private var allStreamsHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(StreamEmptyCopy.allStreamsTitle(availableRanked.count))
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
            Spacer(minLength: 8)
            if !loader.isFinished {
                Text(StreamEmptyCopy.pendingLabel(loader.pendingSourceCount))
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(StreamPickerFilter.allCases) { filter in
                    VesperFilterChip(
                        title: filter.title,
                        isSelected: selectedFilter == filter
                    ) {
                        selectedFilter = filter
                    }
                }
            }
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private var listContent: some View {
        if filteredStreams.isEmpty {
            if loader.isFinished {
                VStack(alignment: .leading, spacing: 10) {
                    if context.purpose == .download, availableRanked.isEmpty {
                        Text("This one is play only. There’s no download for it.")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.86))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("No streams match \(selectedFilter.title).")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.86))
                        if selectedFilter != .all {
                            Button("Show All") {
                                selectedFilter = .all
                            }
                            .buttonStyle(VesperGlassPillButtonStyle())
                        }
                    }
                }
                .padding(.vertical, 20)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("Checking your sources…")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .padding(.vertical, 24)
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(filteredStreams, id: \.stream.id) { ranked in
                    streamRow(ranked)
                }
            }
        }
    }

    private func streamRow(_ ranked: RankedStream) -> some View {
        let stream = ranked.stream
        let blocked = ranked.guardDecision.blockReason
        let isLocal = StreamRowText.isLocalDownload(ranked)
        let quality = StreamRowText.qualityLabel(stream)
        let detail = blocked.map(StreamRowText.blockedLabel) ?? StreamRowText.codecAndSoundLabel(for: stream)
        let way = StreamRowText.wayLabel(for: ranked)
        let size = StreamRowText.sizeLabel(stream.sizeBytes)
        let state = downloadStates[stream.id]
        let compact = layout == .compact
        let label = [quality, detail, way, size].compactMap { $0 }.joined(separator: ", ")

        return Button {
            handleTap(ranked)
        } label: {
            HStack(spacing: compact ? 10 : 16) {
                Text(quality)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white.opacity(blocked == nil ? 1 : 0.5))
                    .lineLimit(1)
                    .frame(width: compact ? 52 : 66, alignment: .leading)
                Text(detail)
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(blocked == nil ? 0.86 : 0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if context.purpose == .download, let state {
                    downloadStateLabel(state)
                }
                Text(way)
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let size {
                    Text(size)
                        .font(.system(size: 15).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .frame(width: compact ? 62 : 78, alignment: .trailing)
                }
            }
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(blocked != nil)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)
        }
        .accessibilityLabel(label)
        .accessibilityValue(blocked != nil ? "Blocked" : "")
        .accessibilityHint(blocked == nil ? (context.purpose == .download ? "Downloads this stream" : "Plays this stream") : "")
    }

    @ViewBuilder
    private func downloadStateLabel(_ state: StreamDownloadRowState) -> some View {
        switch state {
        case .downloading:
            ProgressView()
                .controlSize(.small)
                .tint(.white)
        case .downloaded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(VesperTheme.success)
                .accessibilityLabel("Downloaded")
        }
    }

    // MARK: - Actions

    private func handleTap(_ ranked: RankedStream) {
        guard ranked.isAllowed, !ranked.opensWebPage else { return }
        switch context.purpose {
        case .play:
            onPlay(ranked, loader.ranked)
        case .download:
            download(ranked)
        }
    }

    private func download(_ ranked: RankedStream) {
        guard ranked.isAllowed, !ranked.opensWebPage else { return }
        let stream = ranked.stream
        guard stream.allowsDownload else {
            downloadError = AppContainerError.downloadNotOffered.localizedDescription
            return
        }
        if ranked.isLocalDownload || StreamRanker.isLocalDownload(stream) {
            downloadFeedback = "Already on this iPad."
            return
        }
        guard downloadStates[stream.id] == nil else { return }
        downloadStates[stream.id] = .downloading
        downloadError = nil
        downloadFeedback = nil
        let title = context.title
        let episode = context.episode
        Task { @MainActor in
            do {
                let item = try await container.download(stream: stream, title: title, episode: episode)
                downloadStates[stream.id] = .downloaded
                if item.state == .completed {
                    downloadFeedback = "Already in Downloads: \(item.displayName)"
                } else if item.state == .queued, let reason = item.waitingReason {
                    downloadFeedback = "Download queued: \(item.displayName) — \(reason)"
                } else if item.state == .queued {
                    downloadFeedback = "Download queued: \(item.displayName)"
                } else {
                    downloadFeedback = "Download started: \(item.displayName)"
                }
            } catch {
                downloadStates[stream.id] = nil
                downloadError = error.localizedDescription
            }
        }
    }
}
