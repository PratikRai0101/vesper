import SwiftUI

/// The Caminandes page opened from its tile on the Studio page. Three short
/// films, played and tracked like films, with the series' facts in one place.
struct StudioSeriesView: View {
    let seriesID: String

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var isStarting = false
    @State private var notice: String?
    @State private var pickerContext: StreamPickerContext?
    @State private var pickerLoader: TitleStreamsLoader?

    private var series: BlenderStudioSeries? {
        BlenderStudioCatalog.series(id: seriesID)
    }

    private var enabled: Bool {
        container.profileManager.settings.blenderStudioEnabled
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            if let series, enabled {
                page(series, width: proxy.size.width, layout: layout)
                    .overlay {
                        if let context = pickerContext, let loader = pickerLoader {
                            StreamPickerOverlay(
                                context: context,
                                loader: loader,
                                onClose: { closePicker() },
                                onPlay: { stream, available in
                                    start(stream: stream, available: available, context: context)
                                },
                                onOpenSources: {
                                    closePicker()
                                    router.open(.sources)
                                },
                                onOpenTitle: { title in
                                    closePicker()
                                    router.push(title)
                                },
                                onOpenSettings: {
                                    closePicker()
                                    router.openSettings(.filmInformation)
                                }
                            )
                            .transition(.opacity)
                            .zIndex(20)
                        }
                    }
            } else {
                Color.black
                    .ignoresSafeArea()
                    .onAppear { router.goBack() }
            }
        }
        .background(VesperTheme.canvas.ignoresSafeArea())
        .onChange(of: enabled) { _, isOn in
            if !isOn { router.goBack() }
        }
        .onDisappear { pickerLoader?.cancel() }
    }

    // MARK: - Page

    private func page(_ series: BlenderStudioSeries, width: CGFloat, layout: VesperLayoutClass) -> some View {
        let margin = layout.horizontalMargin
        let heroHeight: CGFloat = switch layout {
        case .landscape: 663
        case .portrait: 700
        case .compact: 470
        }
        let contentTop: CGFloat = switch layout {
        case .landscape: 176
        case .portrait: 270
        case .compact: 128
        }
        let episodesTop: CGFloat = switch layout {
        case .landscape: 518
        case .portrait: 560
        case .compact: 420
        }

        return ZStack(alignment: .topLeading) {
            ScrollView {
                ZStack(alignment: .topLeading) {
                    StudioHeroBackdrop(
                        backdropPath: series.backdropPath,
                        width: width,
                        height: heroHeight
                    )

                    heroText(series, layout: layout, width: width)
                        .padding(.leading, margin)
                        .padding(.trailing, margin)
                        .padding(.top, contentTop)

                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: episodesTop)

                        if let notice {
                            VesperMessageBanner(
                                tone: .warning,
                                message: notice,
                                actionTitle: "Dismiss",
                                action: { self.notice = nil }
                            )
                            .padding(.horizontal, margin)
                            .padding(.bottom, 14)
                        }

                        episodesSection(series, layout: layout)

                        StudioLandscapeShelf(
                            title: "More from Blender Studio",
                            items: BlenderStudioCatalog.moreFromItems(
                                excluding: series.episodes.first ?? BlenderStudioCatalog.films[0]
                            ),
                            layout: layout,
                            showsArrow: true,
                            onHeadingTap: { router.openStudio() },
                            onSelect: { item in openShelfItem(item) }
                        )
                        .padding(.top, 40)

                        Color.clear.frame(height: 56)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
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
            .padding(.leading, layout == .compact ? 16 : 32)
        }
    }

    private func heroText(
        _ series: BlenderStudioSeries,
        layout: VesperLayoutClass,
        width: CGFloat
    ) -> some View {
        let margin = layout.horizontalMargin
        let titleSize: CGFloat = layout == .compact ? 48 : 76
        let playEpisode = playEpisode(for: series)
        let facts = factsLine(series)
        return VStack(alignment: .leading, spacing: 13) {
            Text(series.title)
                .font(.system(size: titleSize, weight: .heavy))
                .tracking(-titleSize * 0.02)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(facts)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(series.overview)
                .font(.system(size: 17))
                .lineSpacing(5)
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440, alignment: .leading)

            HStack(spacing: 12) {
                VesperPrimaryPillButton(
                    title: "Play Episode \(playEpisode.episodeNumber ?? 1)",
                    systemImage: "play.fill"
                ) {
                    play(playEpisode)
                }
                .disabled(isStarting)
                .opacity(isStarting ? 0.65 : 1)
            }
            .padding(.top, 6)

            Button {
                openPicker(for: playEpisode)
            } label: {
                HStack(spacing: 10) {
                    Text(playLine(for: playEpisode))
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Change")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(minHeight: VesperLayout.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(playLine(for: playEpisode)), Change")
            .accessibilityHint("Opens the stream page")
        }
        .frame(maxWidth: layout == .compact ? .infinity : 560, alignment: .leading)
    }

    // MARK: - Episodes

    private func episodesSection(_ series: BlenderStudioSeries, layout: VesperLayoutClass) -> some View {
        let margin = layout.horizontalMargin
        let cardWidth: CGFloat = switch layout {
        case .landscape: 300
        case .portrait: 280
        case .compact: 248
        }
        return VStack(alignment: .leading, spacing: 6) {
            VesperSectionHeading(title: "Season 1")
                .padding(.horizontal, margin)
                .padding(.bottom, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(series.episodes) { episode in
                        episodeCard(episode, width: cardWidth)
                    }
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
    }

    private func episodeCard(_ film: BlenderStudioFilm, width: CGFloat) -> some View {
        let number = film.episodeNumber ?? 1
        let name = Self.shortEpisodeName(film.title)
        let status = episodeStatus(film)
        return Button {
            play(film)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VesperArtworkView(
                    url: TMDBImageURL.backdrop(film.backdropPath, size: "w780"),
                    cornerRadius: 14,
                    placeholderIcon: "photo"
                )
                .frame(width: width, height: width * 9 / 16)

                Text("\(number). \(name)")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 11)

                Text(film.overview)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .foregroundStyle(.white.opacity(0.70))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)

                HStack(spacing: 6) {
                    if status.watched {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text(status.text)
                        .font(.system(size: 14))
                }
                .foregroundStyle(.white.opacity(0.70))
                .padding(.top, 6)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(number). \(name). \(film.overview) \(status.text)")
    }

    private func episodeStatus(_ film: BlenderStudioFilm) -> (text: String, watched: Bool) {
        let title = BlenderStudioCatalog.title(for: film)
        let progress = container.profileManager.watchProgress
            .first { item in
                guard item.target.titleID == title.id else { return false }
                if case .title = item.target { return true }
                return false
            }
        if let progress {
            if progress.isCompleted { return ("Watched", true) }
            if progress.positionSeconds > 0, progress.durationSeconds > 0 {
                let left = max(1, Int(((progress.durationSeconds - progress.positionSeconds) / 60).rounded()))
                return ("\(left) min left", false)
            }
        }
        return ("\(film.minutes) min", false)
    }

    private func playEpisode(for series: BlenderStudioSeries) -> BlenderStudioFilm {
        let firstUnfinished = series.episodes.first { !episodeStatus($0).watched }
        return firstUnfinished ?? series.episodes.last ?? BlenderStudioCatalog.films[0]
    }

    private func factsLine(_ series: BlenderStudioSeries) -> String {
        let count = series.episodes.count
        let genre = series.genres.first ?? "Comedy"
        let years = series.startYear == series.endYear
            ? "\(series.startYear)"
            : "\(series.startYear)–\(series.endYear)"
        return "\(genre) · \(years) · \(count == 1 ? "1 episode" : "\(count) episodes") · \(qualityText(for: series))"
    }

    private func streams(for film: BlenderStudioFilm) -> [Stream] {
        guard let list = container.blenderStudioSource.immediateFileList(for: film) else { return [] }
        return BlenderStudioStreamMapper.streams(for: film, list: list)
    }

    private func qualityText(for series: BlenderStudioSeries) -> String {
        let all = series.episodes.flatMap(streams(for:))
        guard let best = all.max(by: {
            StreamRowText.resolutionTier(for: $0) < StreamRowText.resolutionTier(for: $1)
        }) else { return "1080p" }
        return StreamRowText.qualityLabel(best)
    }

    private func qualityLabel(for film: BlenderStudioFilm) -> String? {
        let all = streams(for: film)
        guard let best = all.max(by: {
            StreamRowText.resolutionTier(for: $0) < StreamRowText.resolutionTier(for: $1)
        }) else { return nil }
        return StreamRowText.qualityLabel(best)
    }

    private func playLine(for film: BlenderStudioFilm) -> String {
        let quality = qualityLabel(for: film) ?? "1080p"
        return "Plays in \(quality), direct"
    }

    static func shortEpisodeName(_ title: String) -> String {
        if let range = title.range(of: ": ") {
            return String(title[range.upperBound...])
        }
        return title
    }

    // MARK: - Playing

    private func play(_ film: BlenderStudioFilm) {
        guard !isStarting else { return }
        isStarting = true
        notice = nil
        let source = container.blenderStudioSource
        let title = BlenderStudioCatalog.title(for: film)
        Task { @MainActor in
            defer { isStarting = false }
            let ranked = container.rankStreams(await source.streams(for: film))
            guard let best = ranked.first(where: { $0.isAllowed && !$0.opensWebPage }) else {
                notice = "Couldn’t find a stream for \(film.title). Try again in a moment."
                return
            }
            await container.startPlayback(
                title: title,
                initialStream: best,
                availableStreams: ranked
            )
        }
    }

    private func openPicker(for film: BlenderStudioFilm) {
        let title = BlenderStudioCatalog.title(for: film)
        let loader = TitleStreamsLoader(container: container, title: title, episode: nil)
        loader.startIfNeeded()
        pickerLoader?.cancel()
        pickerLoader = loader
        pickerContext = StreamPickerContext(
            title: title,
            episode: nil,
            nextEpisode: nil,
            purpose: .play
        )
    }

    private func closePicker() {
        pickerLoader?.cancel()
        pickerLoader = nil
        pickerContext = nil
    }

    private func start(stream: RankedStream, available: [RankedStream], context: StreamPickerContext) {
        closePicker()
        Task { @MainActor in
            await container.startPlayback(
                title: context.title,
                episode: nil,
                nextEpisode: nil,
                initialStream: stream,
                availableStreams: available
            )
        }
    }

    private func openShelfItem(_ item: BlenderStudioShelfItem) {
        switch item.destination {
        case .film(let film):
            router.push(BlenderStudioCatalog.title(for: film))
        case .series(let series):
            router.openStudioSeries(series.id)
        }
    }
}
