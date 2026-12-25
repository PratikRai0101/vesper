import SwiftUI

enum DownloadsDialog: Identifiable {
    case stop(DownloadItem)
    case delete(DownloadItem)
    case clearCache(Int64)

    var id: String {
        switch self {
        case .stop(let item): return "stop:\(item.id)"
        case .delete(let item): return "delete:\(item.id)"
        case .clearCache(let bytes): return "clear:\(bytes)"
        }
    }

    var copy: DownloadDialogText {
        switch self {
        case .stop(let item): return DownloadsDialogCopy.stop(item)
        case .delete(let item): return DownloadsDialogCopy.delete(item)
        case .clearCache(let bytes): return DownloadsDialogCopy.clearCache(cacheBytes: bytes)
        }
    }
}

struct DownloadsView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var model: DownloadsModel?
    @State private var recommendations = HomeRecommendationsLoader()
    @State private var activeDialog: DownloadsDialog?
    @State private var isClearingCache = false

    private var manager: ProfileManager { container.profileManager }

    private var recommendationKey: String {
        guard let profileID = manager.activeProfileID else { return "none" }
        let settings = manager.settings
        return [
            profileID.uuidString,
            RecommendationFingerprint.make(profileID: profileID, state: manager.activeProfileState),
            settings.tmdbAPIKey,
            settings.tmdbBaseURL
        ].joined(separator: "|")
    }

    private var progressKey: String {
        let state = manager.activeProfileState
        let progress = state.watchProgress.map {
            "\($0.id)|\($0.positionSeconds)|\($0.durationSeconds)|\($0.isCompleted)|\($0.updatedAt.timeIntervalSinceReferenceDate)"
        }.joined(separator: ";")
        return "\(manager.activeProfileID?.uuidString ?? "none")|\(progress)"
    }

    private var suggestions: [DownloadSuggestion] {
        let state = manager.activeProfileState
        return DownloadSuggestions.worthTaking(
            rankedPool: recommendations.rankedPool,
            pickerSuggestions: recommendations.pickerSuggestions,
            state: state,
            rememberedStreams: state.rememberedStreams
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("downloads-top")

                        if let model {
                            if let message = model.actionError {
                                VesperMessageBanner(
                                    tone: .error,
                                    message: message,
                                    actionTitle: "Dismiss",
                                    action: { model.clearActionError() }
                                )
                                .padding(.top, layout == .compact ? 88 : 96)
                            }

                            if model.hasLoaded {
                                if model.onTheWay.isEmpty && model.finishedGroups.isEmpty {
                                    DownloadsEmptyState(
                                        layout: layout,
                                        freeBytes: model.space.freeBytes,
                                        suggestions: suggestions
                                    ) { title in
                                        router.push(title)
                                    }
                                } else {
                                    downloadsContent(
                                        model: model,
                                        layout: layout,
                                        contentWidth: proxy.size.width - margin * 2
                                    )
                                }
                            } else {
                                Color.clear.frame(height: 200)
                            }
                        }
                        Color.clear.frame(height: 48)
                    }
                    .padding(.horizontal, margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .background(VesperTheme.pageBackground.ignoresSafeArea())
                .onChange(of: router.scrollToTopSignal) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        scrollProxy.scrollTo("downloads-top", anchor: .top)
                    }
                }
            }
        }
        .task {
            if model == nil {
                model = makeModel()
            }
            if let model {
                await model.run()
            }
        }
        .task(id: recommendationKey) {
            let settings = manager.settings
            await recommendations.load(
                profileID: manager.activeProfileID,
                state: manager.activeProfileState,
                service: container.recommendationService,
                tmdbKey: settings.tmdbAPIKey,
                tmdbBaseURL: container.tmdbClient.baseURL.absoluteString
            )
        }
        .onChange(of: progressKey) { _, _ in
            model?.setProgress(manager.watchProgress)
        }
        .overlay {
            if let dialog = activeDialog {
                ZStack {
                    VesperTheme.scrim
                        .ignoresSafeArea()
                        .onTapGesture { activeDialog = nil }
                    VesperConfirmationDialog(
                        title: dialog.copy.title,
                        message: dialog.copy.message,
                        destructiveTitle: dialog.copy.destructiveTitle,
                        safeTitle: dialog.copy.safeTitle,
                        onDestructive: { confirm(dialog) },
                        onSafe: { activeDialog = nil }
                    )
                    .padding(24)
                }
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .animation(.easeOut(duration: 0.18), value: activeDialog?.id)
    }

    // MARK: - Model

    private func makeModel() -> DownloadsModel {
        let container = self.container
        let model = DownloadsModel()
        model.configure(
            driver: container.downloadManager,
            resolveMetadata: { item in
                let resolved = await container.resolveTitleAndEpisode(for: item)
                return DownloadMetadata(title: resolved.title, episode: resolved.episode)
            },
            progressProvider: {
                container.profileManager.watchProgress
            },
            cacheProvider: {
                (
                    container.streamCacheManager.totalCacheBytes(),
                    container.profileManager.settings.streamCacheLimitBytes
                )
            },
            freeBytesProvider: {
                DirectDownloadRules.availableDiskBytes(at: container.streamCacheManager.cacheDirectory)
            }
        )
        return model
    }

    // MARK: - Content

    private func topInset(for layout: VesperLayoutClass) -> CGFloat {
        layout == .compact ? 100 : 112
    }

    private func columnsTop(
        for layout: VesperLayoutClass,
        hasReady: Bool,
        topInset: CGFloat
    ) -> CGFloat {
        guard hasReady else { return topInset }
        switch layout {
        case .landscape: return 57
        case .portrait: return 64
        case .compact: return 32
        }
    }

    @ViewBuilder
    private func downloadsContent(
        model: DownloadsModel,
        layout: VesperLayoutClass,
        contentWidth: CGFloat
    ) -> some View {
        let top = topInset(for: layout)
        let columns = columnsTop(
            for: layout,
            hasReady: !model.readyPicks.isEmpty,
            topInset: top
        )

        if !model.readyPicks.isEmpty {
            DownloadsReadySection(picks: model.readyPicks, layout: layout) { downloadID in
                playDownload(id: downloadID, model: model)
            }
            .padding(.top, top)
        }

        if layout == .landscape {
            landscapeColumns(model: model, columnsTop: columns, contentWidth: contentWidth)
        } else {
            stackedColumns(model: model, layout: layout, columnsTop: columns)
        }
    }

    private func spaceSection(
        model: DownloadsModel,
        layout: VesperLayoutClass
    ) -> DownloadsSpaceSection {
        DownloadsSpaceSection(
            space: model.space,
            layout: layout,
            isClearing: isClearingCache
        ) {
            activeDialog = .clearCache(model.space.cacheBytes)
        }
    }

    @ViewBuilder
    private func landscapeColumns(
        model: DownloadsModel,
        columnsTop: CGFloat,
        contentWidth: CGFloat
    ) -> some View {
        let rightWidth = min(376, max(280, contentWidth - 650 - 72))
        HStack(alignment: .top, spacing: 72) {
            VStack(alignment: .leading, spacing: 0) {
                if !model.onTheWay.isEmpty {
                    DownloadsOnTheWaySection(
                        rows: model.onTheWay,
                        onToggle: { id in Task { await model.toggle(rowID: id) } },
                        onDelete: { id in requestStop(id: id, model: model) }
                    )
                    .padding(.top, columnsTop)
                }
                if !model.finishedGroups.isEmpty {
                    DownloadsFinishedSection(
                        groups: model.finishedGroups,
                        onPlay: { item in play(item) },
                        onDelete: { item in activeDialog = .delete(item) }
                    )
                    .padding(.top, model.onTheWay.isEmpty ? columnsTop : 44)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            spaceSection(model: model, layout: .landscape)
                .frame(width: rightWidth, alignment: .leading)
                .padding(.top, columnsTop)
        }
    }

    @ViewBuilder
    private func stackedColumns(
        model: DownloadsModel,
        layout: VesperLayoutClass,
        columnsTop: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.onTheWay.isEmpty {
                DownloadsOnTheWaySection(
                    rows: model.onTheWay,
                    onToggle: { id in Task { await model.toggle(rowID: id) } },
                    onDelete: { id in requestStop(id: id, model: model) }
                )
                .padding(.top, columnsTop)
            }
            spaceSection(model: model, layout: layout)
                .padding(.top, model.onTheWay.isEmpty ? columnsTop : 50)
            if !model.finishedGroups.isEmpty {
                DownloadsFinishedSection(
                    groups: model.finishedGroups,
                    onPlay: { item in play(item) },
                    onDelete: { item in activeDialog = .delete(item) }
                )
                .padding(.top, 44)
            }
        }
    }

    // MARK: - Actions

    private func playDownload(id: String, model: DownloadsModel) {
        guard let item = model.item(id: id) else { return }
        play(item)
    }

    private func play(_ item: DownloadItem) {
        Task {
            let started = await container.playOfflineDownload(item)
            if !started {
                model?.reportError("Could not find the local video file for \(item.displayName).")
            }
        }
    }

    private func requestStop(id: String, model: DownloadsModel) {
        guard let item = model.item(id: id) else { return }
        activeDialog = .stop(item)
    }

    private func confirm(_ dialog: DownloadsDialog) {
        activeDialog = nil
        switch dialog {
        case .stop(let item), .delete(let item):
            Task {
                await model?.delete(id: item.id)
            }
        case .clearCache:
            guard !isClearingCache else { return }
            isClearingCache = true
            Task {
                await container.clearStreamCache()
                model?.refreshSpace()
                isClearingCache = false
            }
        }
    }
}
