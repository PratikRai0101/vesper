import SwiftUI

struct TrailerPresentation: Identifiable {
    let id = UUID()
    let key: String
    let title: String
}

/// Film and series page: full-bleed hero, Play/Resume with the Stream used
/// last or the best one, Stream line with Change, full "More like this",
/// "More from …", who made it / good to know (film), and the season chip with
/// Episode cards and long-press actions (series).
struct TitleDetailView: View {
    let title: Title

    @Environment(AppContainer.self) var container
    @Environment(AppRouter.self) var router

    @State var loader: TitleDetailLoader?
    @State var streamsLoader: TitleStreamsLoader?
    @State var selectedSeason: Int?
    @State var episodes: [Episode] = []
    @State var isLoadingEpisodes = false
    @State var episodesError: String?
    @State var episodeLoadGeneration = 0
    @State var appliedDetailsVersion = 0

    @State var pickerContext: StreamPickerContext?
    @State var pickerLoader: TitleStreamsLoader?
    @State var pickerOwnsLoader = false

    @State var noticeMessage: String?
    @State var isAggregating = false
    @State var playTask: Task<Void, Never>?
    @State var libraryBusy = false
    @State var feedbackBusy = false
    @State var trailerItem: TrailerPresentation?

    @State var moreLikeResults: [Title] = []
    @State var isLoadingMoreLike = true
    @State var moreFromItems: [Title] = []


    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            let backdropHeight = self.backdropHeight(layout: layout)

            ZStack(alignment: .topLeading) {
                VesperTheme.canvas.ignoresSafeArea()

                ScrollView {
                    ZStack(alignment: .topLeading) {
                        TitleDetailBackdropView(
                            title: currentTitle,
                            layout: layout,
                            width: proxy.size.width,
                            height: backdropHeight
                        )

                        VStack(alignment: .leading, spacing: 0) {
                            TitleDetailHeroView(
                                title: currentTitle,
                                details: details,
                                layout: layout,
                                facts: TitleDetailCopy.factsLine(
                                    title: currentTitle,
                                    details: details,
                                    summary: playbackSummary,
                                    episodeCount: episodes.count
                                ),
                                primaryTitle: primaryButtonTitle,
                                isAggregating: isAggregating,
                                trailerAvailable: trailerKey != nil,
                                isInLibrary: isInLibrary,
                                libraryBusy: libraryBusy,
                                feedback: currentFeedback,
                                statusText: playbackSummary.statusText,
                                onPlay: playPrimary,
                                onTrailer: openTrailer,
                                onLibrary: toggleLibrary,
                                onLove: { toggleFeedback(.liked) },
                                onNotForMe: { toggleFeedback(.disliked) },
                                onDownload: openDownloadPicker,
                                onChange: openChangeStream
                            )

                            statusMessages(layout: layout, margin: margin)
                            sections(layout: layout)
                            Color.clear.frame(height: 56)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .scrollIndicators(.hidden)
                .background(VesperTheme.canvas)

                VesperRoundIconButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: "Back",
                    size: VesperLayout.backButtonSize,
                    fill: .glass,
                    iconSize: 19,
                    iconWeight: .semibold,
                    action: { router.goBack() }
                )
                .padding(.top, 26)
                .padding(.leading, 32)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay {
                if let context = pickerContext, let loader = pickerLoader {
                    StreamPickerOverlay(
                        context: context,
                        loader: loader,
                        onClose: { closePicker(cancelOwned: true) },
                        onPlay: { stream, available in
                            startFromPicker(
                                context: context,
                                loader: loader,
                                stream: stream,
                                available: available
                            )
                        },
                        onOpenSources: {
                            closePicker(cancelOwned: true)
                            router.open(.sources)
                        },
                        onOpenTitle: { target in
                            closePicker(cancelOwned: true)
                            router.push(target)
                        },
                        onOpenSettings: {
                            closePicker(cancelOwned: true)
                            router.openSettings(.filmInformation)
                        }
                    )
                    .transition(.opacity)
                    .zIndex(20)
                }
            }
        }
        .background(VesperTheme.canvas.ignoresSafeArea())
        .fullScreenCover(item: $trailerItem) { item in
            YouTubeTrailerSheet(videoKey: item.key, title: item.title)
        }
        .task(id: title.id) {
            await loadInitialDetails()
        }
        .task(id: loader?.detailsVersion) {
            await applyVersionIfNeeded()
        }
        .task(id: streamsTaskKey) {
            syncStreamsLoader()
        }
        .task(id: moreLikeTaskKey) {
            await loadMoreLike()
        }
        .task(id: moreFromTarget) {
            await loadMoreFrom(moreFromTarget)
        }
        .onDisappear {
            cancelPlayTask()
        }
    }

    private func backdropHeight(layout: VesperLayoutClass) -> CGFloat {
        switch (layout, currentTitle.kind) {
        case (.landscape, .movie): return 760
        case (.landscape, .series): return 672
        case (.portrait, _): return 800
        case (.compact, _): return 540
        }
    }

    // MARK: - Messages

    @ViewBuilder
    private func statusMessages(layout: VesperLayoutClass, margin: CGFloat) -> some View {
        let showsFallback = usingCinemetaFallback && !tmdbKeyEmpty
        let showsLoading = isLoadingDetails && details == nil
        if noticeMessage != nil || showsFallback || detailsError != nil || showsLoading {
            VStack(alignment: .leading, spacing: 10) {
                if let noticeMessage {
                    VesperMessageBanner(
                        tone: .warning,
                        message: noticeMessage,
                        actionTitle: "Dismiss",
                        action: { self.noticeMessage = nil }
                    )
                }
                if showsFallback {
                    VesperMessageBanner(
                        tone: .warning,
                        message: "TMDB unreachable — showing Cinemeta catalog",
                        actionTitle: "Retry",
                        action: { Task { await loader?.reload() } }
                    )
                }
                if let detailsError {
                    VesperMessageBanner(
                        tone: .error,
                        message: detailsError,
                        actionTitle: "Retry",
                        action: { Task { await loader?.reload() } }
                    )
                    if tmdbKeyEmpty && !usingCinemetaFallback {
                        Button {
                            router.openSettings(.filmInformation)
                        } label: {
                            Label("Add TMDB API Key in Settings", systemImage: "key.horizontal")
                        }
                        .buttonStyle(VesperGlassPillButtonStyle())
                    }
                }
                if showsLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Loading Title details…")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func sections(layout: VesperLayoutClass) -> some View {
        VStack(alignment: .leading, spacing: layout == .landscape ? 40 : (layout == .portrait ? 36 : 32)) {
            if currentTitle.kind == .series {
                SeriesEpisodesSection(
                    title: currentTitle,
                    details: details,
                    episodes: episodes,
                    selectedSeason: selectedSeason,
                    isLoadingEpisodes: isLoadingEpisodes,
                    episodesError: episodesError,
                    emptyMessage: seriesEmptyMessage,
                    showsSettingsButton: seriesShowsSettingsButton,
                    watchProgress: container.profileManager.watchProgress,
                    layout: layout,
                    onSelectSeason: selectSeason,
                    onPlayEpisode: { beginPlay(episode: $0) },
                    onDownloadEpisode: { openDownloadPicker(episode: $0) },
                    onChooseStream: { openStreamPage(episode: $0, purpose: .play) },
                    onMarkWatched: { markEpisodeWatched($0) },
                    onMarkUnwatched: { markEpisodeUnwatched($0) },
                    onRetry: {
                        if let season = selectedSeason {
                            Task { await loadEpisodes(season: season, tmdbID: currentTitle.tmdbID) }
                        }
                    },
                    onOpenSettings: { router.openSettings(.filmInformation) }
                )
            }

            TitleMoreLikeShelfView(
                items: moreLikeResults,
                isLoading: isLoadingMoreLike,
                layout: layout,
                onOpenTitle: { router.push($0) },
                onOpenAll: { router.openMore(.moreLike(currentTitle)) }
            )

            if let film = blenderFilm {
                StudioLandscapeShelf(
                    title: "More from Blender Studio",
                    items: BlenderStudioCatalog.moreFromItems(excluding: film),
                    layout: layout,
                    onHeadingTap: { router.openStudio() },
                    onSelect: { router.open($0) }
                )
            } else if let target = moreFromTarget {
                TitleMoreFromShelfView(
                    name: target.name,
                    items: moreFromItems,
                    layout: layout,
                    onOpenTitle: { router.push($0) },
                    onOpenAll: { router.openMore(target.source) }
                )
            }

            if currentTitle.kind == .movie {
                let who = TitleDetailCopy.whoMadeItRows(details: details)
                let good = TitleDetailCopy.goodToKnowRows(
                    title: currentTitle,
                    details: details,
                    ranked: streamsLoader?.ranked ?? []
                ) + (blenderFilm.map { [TitleFactRow(label: "Credit", value: $0.credit)] } ?? [])
                if !who.isEmpty || !good.isEmpty {
                    TitleFactsColumnsView(
                        whoRows: who,
                        goodRows: good,
                        layout: layout
                    )
                }
            }
        }
    }

}
