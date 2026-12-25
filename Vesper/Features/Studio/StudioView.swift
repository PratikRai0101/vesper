import SwiftUI

/// G-Studio / P-Studio: Blender Studio's open films that come with Vesper.
/// Hero with "Play one for me" and "Download all", then the poster grid.
struct StudioView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var files: [String: BlenderStudioFileList]
    @State private var notice: StudioNotice?
    @State private var downloadRequest: StudioDownloadRequest?
    @State private var isStartingPlayback = false

    init() {
        _files = State(initialValue: BlenderStudioBundled.load())
    }

    private var settings: AppSettings { container.profileManager.settings }
    private var enabled: Bool { settings.blenderStudioEnabled }

    private var downloadPlan: [BlenderStudioDownloadPick] {
        BlenderStudioDownloads.plan(
            files: files,
            downloadedTitleIDs: Set(container.downloadManager.downloads.map(\.titleID))
        )
    }

    private var downloadLabel: String {
        let plan = downloadPlan
        guard !plan.isEmpty else { return "All in Downloads" }
        let size = BlenderStudioDownloads.sizeText(BlenderStudioDownloads.totalBytes(plan))
        let isEverything = plan.count == BlenderStudioDownloads.plan(files: files).count
        return isEverything ? "Download all, \(size)" : "Download the rest, \(size)"
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            if enabled {
                page(width: proxy.size.width, layout: layout)
            } else {
                Color.black
                    .ignoresSafeArea()
                    .onAppear { router.goBack() }
            }
        }
        .background(VesperTheme.canvas.ignoresSafeArea())
        .task(id: enabled) {
            guard enabled else { return }
            await loadFileLists()
        }
        .onChange(of: enabled) { _, isOn in
            if !isOn { router.goBack() }
        }
        .vesperModal(isPresented: downloadRequest != nil, onDismiss: { downloadRequest = nil }) {
            if let request = downloadRequest {
                downloadDialog(request)
            }
        }
    }

    // MARK: - Page

    private func page(width: CGFloat, layout: VesperLayoutClass) -> some View {
        let margin = layout.horizontalMargin
        let heroHeight: CGFloat = switch layout {
        case .landscape: 560
        case .portrait: 640
        case .compact: 420
        }
        let gridTop: CGFloat = switch layout {
        case .landscape: 536
        case .portrait: 600
        case .compact: 388
        }
        let bottomInset: CGFloat = switch layout {
        case .landscape: 90
        case .portrait: 100
        case .compact: 40
        }

        return ZStack(alignment: .topLeading) {
            ScrollView {
                ZStack(alignment: .topLeading) {
                    StudioHeroBackdrop(
                        backdropPath: BlenderStudioCatalog.films.first(where: { $0.id == "sprite-fright" })?.backdropPath,
                        width: width,
                        height: heroHeight
                    )

                    heroContent(width: width, layout: layout, heroHeight: heroHeight, bottomInset: bottomInset)

                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: gridTop)
                        if let notice {
                            VesperMessageBanner(
                                tone: notice.tone,
                                message: notice.text,
                                actionTitle: "Dismiss",
                                action: { self.notice = nil }
                            )
                            .padding(.horizontal, margin)
                            .padding(.bottom, 16)
                        }
                        posterGrid(layout: layout, width: width)
                        Text(BlenderStudioCatalog.attribution)
                            .font(.system(size: 15))
                            .foregroundStyle(VesperTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, margin)
                            .padding(.top, 34)
                            .accessibilityLabel("Credit: \(BlenderStudioCatalog.attribution)")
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

    // MARK: - Hero text and buttons

    private func heroContent(
        width: CGFloat,
        layout: VesperLayoutClass,
        heroHeight: CGFloat,
        bottomInset: CGFloat
    ) -> some View {
        let margin = layout.horizontalMargin
        let titleSize: CGFloat = layout == .compact ? 44 : 64
        let quote = BlenderStudioCatalog.headline()

        return VStack(alignment: .leading, spacing: 16) {
            Text("Blender Studio")
                .font(.system(size: titleSize, weight: .heavy))
                .tracking(-titleSize * 0.03)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(quote)
                .font(.system(size: 18))
                .lineSpacing(8)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)

            if layout == .compact {
                VStack(alignment: .leading, spacing: 12) {
                    playOneButton
                    downloadAllButton
                }
                .padding(.top, 4)
            } else {
                HStack(spacing: 12) {
                    playOneButton
                    downloadAllButton
                }
                .padding(.top, 4)
            }
        }
        .padding(.leading, margin)
        .padding(.trailing, layout == .compact ? margin : 24)
        .padding(.bottom, bottomInset)
        .frame(width: width, height: heroHeight, alignment: .bottomLeading)
    }

    private var playOneButton: some View {
        Button(action: playOneForMe) {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.system(size: 21, weight: .bold))
                Text("Play one for me")
            }
            .opacity(isStartingPlayback ? 0.6 : 1)
        }
        .buttonStyle(
            VesperWhitePillButtonStyle(
                trailingPadding: 30,
                leadingPadding: 26
            )
        )
        .disabled(isStartingPlayback)
        .accessibilityLabel("Play one for me")
    }

    private var downloadAllButton: some View {
        Button(action: askToDownloadAll) {
            Text(downloadLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(VesperGlassPillButtonStyle())
        .disabled(downloadPlan.isEmpty)
    }

    // MARK: - Poster grid

    private func posterGrid(layout: VesperLayoutClass, width: CGFloat) -> some View {
        let margin = layout.horizontalMargin
        let count: Int = switch layout {
        case .landscape: 6
        case .portrait: 4
        case .compact: width >= 560 ? 4 : (width >= 420 ? 3 : 2)
        }
        let rowSpacing: CGFloat = layout == .landscape ? 28 : (layout == .portrait ? 14 : 22)
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 80), spacing: 22, alignment: .top),
            count: count
        )
        return LazyVGrid(columns: columns, alignment: .leading, spacing: rowSpacing) {
            ForEach(BlenderStudioCatalog.gridItems) { item in
                gridTile(item)
            }
        }
        .padding(.horizontal, margin)
    }

    private func gridTile(_ item: BlenderStudioGridItem) -> some View {
        Button {
            open(item)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VesperArtworkView(
                    url: TMDBImageURL.poster(item.posterPath, size: "w500"),
                    cornerRadius: 12
                )
                .aspectRatio(VesperTheme.posterAspectRatio, contentMode: .fit)

                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.top, 10)

                Text(item.subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(item.subtitle)")
    }

    // MARK: - Actions

    private func open(_ item: BlenderStudioGridItem) {
        switch item {
        case .film(let film):
            router.push(BlenderStudioCatalog.title(for: film))
        case .series(let series):
            router.openStudioSeries(series.id)
        }
    }

    private func playOneForMe() {
        guard !isStartingPlayback else { return }
        let finished = Set(
            container.profileManager.watchProgress
                .filter(\.isCompleted)
                .map(\.target.titleID)
        )
        guard let film = BlenderStudioPlayOne.randomFilm(finishedTitleIDs: finished) else { return }
        isStartingPlayback = true
        notice = nil
        let source = container.blenderStudioSource
        Task { @MainActor in
            defer { isStartingPlayback = false }
            let streams = await source.streams(for: film)
            let ranked = container.rankStreams(streams)
            guard let best = ranked.first(where: { $0.isAllowed && !$0.opensWebPage }) else {
                notice = StudioNotice(
                    tone: .error,
                    text: "Couldn’t find a stream for \(film.title). Try again in a moment."
                )
                return
            }
            await container.startPlayback(
                title: BlenderStudioCatalog.title(for: film),
                initialStream: best,
                availableStreams: ranked
            )
        }
    }

    private func askToDownloadAll() {
        let plan = downloadPlan
        guard !plan.isEmpty else {
            notice = StudioNotice(tone: .warning, text: "There’s nothing to download right now.")
            return
        }
        let total = BlenderStudioDownloads.totalBytes(plan)
        let free = DirectDownloadRules.availableDiskBytes(
            at: container.downloadManager.downloadsDirectory
        )
        let copy = BlenderStudioDownloadCopy.prompt(
            count: plan.count,
            totalBytes: total,
            freeBytes: free
        )
        downloadRequest = StudioDownloadRequest(picks: plan, copy: copy)
    }

    private func startDownload(_ picks: [BlenderStudioDownloadPick]) {
        downloadRequest = nil
        notice = nil
        Task { @MainActor in
            var started = 0
            var failures: [String] = []
            for pick in picks {
                do {
                    _ = try await container.download(stream: pick.stream, title: pick.title)
                    started += 1
                } catch {
                    failures.append("\(pick.film.title): \(error.localizedDescription)")
                }
            }
            if failures.isEmpty {
                notice = StudioNotice(
                    tone: .success,
                    text: started == 1
                        ? "Downloading 1 film. Follow it in Downloads."
                        : "Downloading \(started) films. Follow them in Downloads."
                )
            } else if started > 0 {
                notice = StudioNotice(
                    tone: .warning,
                    text: "Started \(started) of \(picks.count). \(failures[0])"
                )
            } else {
                notice = StudioNotice(tone: .error, text: failures.first ?? "The downloads didn’t start.")
            }
        }
    }

    // MARK: - Download dialog

    private func downloadDialog(_ request: StudioDownloadRequest) -> some View {
        VesperDialogCard(title: request.copy.title, message: request.copy.message) {
            HStack(spacing: 12) {
                if let confirm = request.copy.confirmTitle {
                    Button {
                        downloadRequest = nil
                    } label: {
                        Text("Not now")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: VesperLayout.primaryButtonHeight)
                            .background(
                                Capsule(style: .continuous).fill(VesperTheme.secondaryFill)
                            )
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Not now")

                    Button {
                        startDownload(request.picks)
                    } label: {
                        Text(confirm)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .frame(height: VesperLayout.primaryButtonHeight)
                            .background(Capsule(style: .continuous).fill(Color.white))
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(confirm)
                } else {
                    Button {
                        downloadRequest = nil
                    } label: {
                        Text("OK")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .frame(height: VesperLayout.primaryButtonHeight)
                            .background(Capsule(style: .continuous).fill(Color.white))
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("OK")
                }
            }
            .padding(.top, 28)
        }
    }

    // MARK: - File lists

    private func loadFileLists() async {
        let source = container.blenderStudioSource
        let films = BlenderStudioCatalog.films
        await withTaskGroup(of: (String, BlenderStudioFileList?).self) { group in
            for film in films {
                group.addTask {
                    let list = await source.fileList(for: film)
                    return (film.fileKey, list)
                }
            }
            for await (key, list) in group {
                guard !Task.isCancelled, let list else { continue }
                files[key] = list
            }
        }
    }
}

private struct StudioNotice: Identifiable, Equatable {
    let id = UUID()
    let tone: VesperMessageBanner.Tone
    let text: String
}

private struct StudioDownloadRequest: Identifiable {
    let id = UUID()
    let picks: [BlenderStudioDownloadPick]
    let copy: BlenderStudioDownloadCopy.Prompt
}

#Preview("Blender Studio") {
    StudioView()
        .environment(AppContainer())
        .environment(AppRouter())
}
