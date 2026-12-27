import SwiftUI

/// Fifteen videos a day, and an end.
struct PicksView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedID: String?
    @State private var tonightPage = 0

    private var picks: PicksModel { container.picks }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            ZStack {
                VesperTheme.canvas.ignoresSafeArea()
                if let edition = picks.edition, !edition.all.isEmpty,
                   edition.day == picks.today || picks.phase == .unreachable || picks.phase == .empty {
                    page(edition, layout: layout, size: proxy.size)
                } else if picks.phase == .unreachable || picks.phase == .empty {
                    nothing(layout: layout)
                } else {
                    HomeLoadingView(size: proxy.size, layout: layout)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Choosing today’s picks")
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .task(id: container.profileManager.activeProfileID) {
            tonightPage = 0
            await picks.prepare()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await picks.prepare() }
        }
        .onChange(of: picks.edition?.day) { _, _ in tonightPage = 0 }
    }

    // MARK: - Page

    private func page(_ edition: PicksEdition, layout: VesperLayoutClass, size: CGSize) -> some View {
        let pages = edition.tonightPages
        let tonight = pages.isEmpty ? [] : pages[tonightPage % pages.count]
        let selected = tonight.first { $0.id == selectedID } ?? tonight.first
        let margin = layout.horizontalMargin

        return ScrollViewReader { scroll in
            ScrollView {
                ZStack(alignment: .top) {
                    PicksHero(
                        videos: tonight,
                        selectedID: selected?.id,
                        layout: layout,
                        width: size.width,
                        height: heroHeight(layout, size),
                        contentHeight: contentHeight(layout, size),
                        animation: reduceMotion ? nil : .easeInOut(duration: 0.45)
                    )
                    .id("top")

                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: contentHeight(layout, size) + 36)
                            .allowsHitTesting(false)
                        VStack(alignment: .leading, spacing: 44) {
                            threeForTonight(tonight, selected: selected, pageCount: pages.count, layout: layout)
                                .padding(.horizontal, margin)
                            continueWatching(layout: layout)
                                .padding(.horizontal, margin)
                            row("Make your own thing", edition.makeYourOwn, layout: layout)
                            if let feature = edition.feature {
                                PicksFeature(video: feature, layout: layout)
                            }
                            row("Documentaries", edition.documentaries, layout: layout)
                            row("Stories that stay with you", edition.stories, layout: layout)
                            watched(layout: layout)
                            ending(edition, layout: layout)
                                .padding(.horizontal, margin)
                        }
                    }
                }
                .padding(.bottom, 48)
            }
            .scrollIndicators(.hidden)
            .onChange(of: router.scrollToTopSignal) { _, _ in
                withAnimation(.easeOut(duration: 0.3)) { scroll.scrollTo("top", anchor: .top) }
            }
        }
    }

    private func heroHeight(_ layout: VesperLayoutClass, _ size: CGSize) -> CGFloat {
        layout == .landscape ? max(640, size.height) : 900
    }

    private func contentHeight(_ layout: VesperLayoutClass, _ size: CGSize) -> CGFloat {
        guard layout == .landscape else { return 640 }
        return layout.heroHeightAboveThreeRow(in: size)
    }

    private func threeForTonight(
        _ videos: [PickVideo], selected: PickVideo?, pageCount: Int, layout: VesperLayoutClass
    ) -> some View {
        VesperThreeRow(
            items: videos.map { video in
                VesperThreeItem(
                    id: video.id,
                    imageURL: video.cardArtworkURLs.first,
                    eyebrow: video.seconds.map(PickLength.label) ?? video.channelName,
                    title: video.title,
                    isSelected: video.id == selected?.id
                )
            },
            layout: layout,
            showsOthersButton: pageCount > 1,
            onSelect: { selectedID = $0.id },
            onShowOthers: {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                    tonightPage += 1
                    selectedID = nil
                }
            }
        )
    }

    /// Videos from Picks that were stopped partway, the latest first.
    @ViewBuilder
    private func continueWatching(layout: VesperLayoutClass) -> some View {
        let started = Array(picks.state.started.prefix(12))
        if !started.isEmpty {
            ContinueWatchingRow(
                entries: [], videos: started, startingID: nil, cardWidth: 260,
                onPlay: { _ in }, onHold: { _ in }
            )
        }
    }

    /// What was watched stays here; the arrow leads to all of it.
    @ViewBuilder
    private func watched(layout: VesperLayoutClass) -> some View {
        let videos = Array(picks.state.finished.prefix(12))
        if !videos.isEmpty || !picks.state.loved.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: videos.isEmpty ? "Loved" : "Watched", showsArrow: true) {
                    router.path.append(.watchedPicks)
                }
                .padding(.horizontal, layout.horizontalMargin)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 17) {
                        ForEach(videos.isEmpty ? picks.state.loved.prefix(12).map(\.video) : videos) {
                            PickCard(video: $0, width: 260)
                        }
                    }
                    .padding(.horizontal, layout.horizontalMargin)
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func row(_ title: String, _ videos: [PickVideo], layout: VesperLayoutClass) -> some View {
        if !videos.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                VesperSectionHeading(title: title)
                    .padding(.horizontal, layout.horizontalMargin)
                    .accessibilityAddTraits(.isHeader)
                if videos.count == 3, layout != .compact {
                    HStack(alignment: .top, spacing: layout == .landscape ? 21 : 17) {
                        ForEach(videos) { PickCard(video: $0) }
                    }
                    .padding(.horizontal, layout.horizontalMargin)
                } else if videos.count == 4, layout == .landscape {
                    HStack(alignment: .top, spacing: 19) {
                        ForEach(videos) { PickCard(video: $0) }
                    }
                    .padding(.horizontal, layout.horizontalMargin)
                } else {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 17) {
                            ForEach(videos) { PickCard(video: $0, width: 260) }
                        }
                        .padding(.horizontal, layout.horizontalMargin)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
    }

    private func ending(_ edition: PicksEdition, layout: VesperLayoutClass) -> some View {
        let isToday = edition.day == picks.today
        let words = VStack(alignment: .leading, spacing: 6) {
            Text(isToday ? "That’s everything for today" : "These are from another day")
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.4)
                .accessibilityAddTraits(.isHeader)
            Text(isToday ? "\(count(edition)) new picks tomorrow morning." : "YouTube can’t be reached right now.")
                .font(VesperFont.footnote)
                .foregroundStyle(VesperTheme.textSecondary)
        }
        let button = isToday
            ? PicksQuietPill(title: "Tune my picks") { router.path.append(.tunePicks) }
            : PicksQuietPill(title: "Try again") { Task { await picks.prepare() } }
        return Group {
            if layout == .compact {
                VStack(alignment: .leading, spacing: 20) { words; button }
            } else {
                HStack { words; Spacer(); button }
            }
        }
        .foregroundStyle(.white)
        .padding(.top, 8)
    }

    /// The page can be shorter after "Not for me"; tomorrow's is full again.
    private func count(_ edition: PicksEdition) -> String {
        picks.state.channels.count >= PicksEdition.size ? "Fifteen" : "There are"
    }

    // MARK: - Nothing to show

    private func nothing(layout: VesperLayoutClass) -> some View {
        let isEmpty = picks.phase == .empty
        return VStack(alignment: .leading, spacing: 0) {
            PickTitle(text: isEmpty ? "Nothing new to show" : "Can’t reach YouTube", size: layout == .compact ? 40 : 52)
            Text(isEmpty
                ? "The channels you kept have nothing you haven’t seen. Add a few more."
                : "Picks come from YouTube, and it didn’t answer. Films and series aren’t affected.")
                .font(VesperFont.messageBody)
                .lineSpacing(5)
                .foregroundStyle(.white)
                .padding(.top, 18)
            HStack(spacing: 12) {
                if isEmpty {
                    VesperPrimaryPillButton(title: "Tune my picks") { router.path.append(.tunePicks) }
                } else {
                    VesperPrimaryPillButton(title: "Try again") { Task { await picks.prepare() } }
                }
            }
            .padding(.top, 32)
        }
        .frame(maxWidth: 600, alignment: .leading)
        .padding(.horizontal, layout == .compact ? VesperLayout.compactMargin : 72)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// Grey capsule from the end of the page and the Tune page.
struct PicksQuietPill: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 26)
                .frame(minHeight: 50)
                .background(Capsule(style: .continuous).fill(VesperTheme.secondaryFill))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

// MARK: - Hero

private struct PicksHero: View {
    @Environment(AppRouter.self) private var router

    let videos: [PickVideo]
    let selectedID: String?
    let layout: VesperLayoutClass
    let width: CGFloat
    let height: CGFloat
    let contentHeight: CGFloat
    let animation: Animation?

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(videos) { video in
                PickArtwork(video: video, isLarge: true)
                    .frame(width: width, height: height)
                    .opacity(video.id == selectedID ? 1 : 0)
            }
            shade
            ForEach(videos) { video in
                VStack(alignment: .leading, spacing: 14) {
                    PickTitle(text: video.title, size: layout == .compact ? 40 : 60)
                    Text(video.subline)
                        .font(VesperFont.heroSubline)
                        .foregroundStyle(.white)
                    PickButtons(video: video) {
                        VesperRoundIconButton(systemImage: "info.circle", accessibilityLabel: "Details") {
                            router.path.append(.pick(video))
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: layout == .portrait ? 600 : 560, alignment: .leading)
                .padding(.horizontal, layout.horizontalMargin)
                .padding(.top, 96)
                .frame(width: width, height: contentHeight, alignment: .bottomLeading)
                .opacity(video.id == selectedID ? 1 : 0)
                .allowsHitTesting(video.id == selectedID)
                .accessibilityHidden(video.id != selectedID)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .clipped()
        .animation(animation, value: selectedID)
        .animation(animation, value: videos.map(\.id))
    }

    private var shade: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.4), location: 0),
                    .init(color: .clear, location: 0.20),
                    .init(color: .clear, location: 0.44),
                    .init(color: .black.opacity(0.7), location: 0.71),
                    .init(color: .black, location: 0.97)
                ],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.68), location: 0),
                    .init(color: .black.opacity(0.42), location: 0.32),
                    .init(color: .clear, location: 0.58)
                ],
                startPoint: .leading, endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
    }
}

/// One video across the whole page, between two rows.
private struct PicksFeature: View {
    let video: PickVideo
    let layout: VesperLayoutClass

    var body: some View {
        GeometryReader { proxy in
            let imageWidth = layout == .landscape ? proxy.size.width * 0.754 : proxy.size.width
            PickArtwork(video: video, isLarge: true)
                .frame(width: imageWidth, height: proxy.size.height)
                .overlay {
                    ZStack {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black.opacity(0.55), location: 0.18),
                                .init(color: .clear, location: 0.42)
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .opacity(layout == .landscape ? 1 : 0.8)
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .clear, location: 0.14),
                                .init(color: .clear, location: layout == .landscape ? 0.86 : 0.3),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 440)
        .overlay(alignment: layout == .landscape ? .leading : .bottomLeading) {
            VStack(alignment: .leading, spacing: 0) {
                PickTitle(text: video.title, size: 38, lines: 4)
                Text(video.subline)
                    .font(VesperFont.heroSubline)
                    .foregroundStyle(.white)
                    .padding(.top, 12)
                PickButtons(video: video) { EmptyView() }
                    .padding(.top, 22)
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, layout.horizontalMargin)
            .padding(.bottom, layout == .landscape ? 0 : 28)
        }
        .contextMenu { PickMenu(video: video) }
    }
}
