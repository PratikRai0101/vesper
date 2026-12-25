import SwiftUI

/// Presents the Stream page over the current page: the rounded panel for
/// N-Streams / P-Streams, or the full-screen "No streams" / "VPN first" pages.
/// Shared by the film and series pages, Download, and Home's "Choose another
/// stream".
struct StreamPickerOverlay: View {
    let context: StreamPickerContext
    let loader: TitleStreamsLoader
    let onClose: () -> Void
    let onPlay: (RankedStream, [RankedStream]) -> Void
    let onOpenSources: () -> Void
    let onOpenTitle: (Title) -> Void
    let onOpenSettings: () -> Void

    @Environment(AppContainer.self) private var container
    @State private var suggestions = StreamSuggestionsLoader()
    @State private var didResumeOnVPN = false

    private var showsNoStreams: Bool {
        loader.isFinished && loader.ranked.isEmpty
    }

    private var offersTorrent: Bool {
        loader.ranked.contains { $0.isAllowed && $0.stream.isTorrent }
    }

    private var showsVPN: Bool {
        loader.isFinished && TitlePlaybackPlanner.vpnRequired(loader.ranked)
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            ZStack {
                if showsVPN {
                    VPNRequiredEmptyPage(
                        title: context.title,
                        onBack: onClose,
                        onCheckAgain: checkVPN,
                        onChangeRule: {
                            onClose()
                            onOpenSettings()
                        }
                    )
                    .transition(.opacity)
                } else if showsNoStreams {
                    NoStreamsEmptyPage(
                        title: context.title,
                        statuses: loader.statuses,
                        hasSources: loader.hasSources,
                        suggestions: suggestions,
                        onBack: onClose,
                        onAskAgain: {
                            didResumeOnVPN = false
                            loader.restart()
                        },
                        onSources: {
                            onClose()
                            onOpenSources()
                        },
                        onOpenTitle: { title in
                            onClose()
                            onOpenTitle(title)
                        }
                    )
                    .transition(.opacity)
                } else {
                    scrim(layout: layout)
                    panel(proxy: proxy, layout: layout)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .background(Color.black.opacity(0.001))
        .accessibilityAddTraits(.isModal)
        .task {
            loader.rerank()
            loader.startIfNeeded()
            if context.resumesPlaybackOnVPN {
                checkVPN()
            }
        }
        .task(id: offersTorrent) {
            guard offersTorrent else { return }
            await container.prewarmTorrentEngineIfAllowed()
        }
        .task(id: showsNoStreams) {
            guard showsNoStreams else { return }
            await suggestions.load(container: container, currentTitle: context.title)
        }
        .task(id: showsVPN) {
            guard showsVPN else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                loader.rerank()
                checkVPN()
                if !showsVPN { return }
            }
        }
        .onDisappear {
            suggestions.cancel()
        }
    }

    private func scrim(layout: VesperLayoutClass) -> some View {
        let opacity: Double
        switch layout {
        case .landscape: opacity = 0.66
        case .portrait: opacity = 0.44
        case .compact: opacity = 0.60
        }
        return Color.black.opacity(opacity)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { onClose() }
            .accessibilityHidden(true)
    }

    private func panel(proxy: GeometryProxy, layout: VesperLayoutClass) -> some View {
        let panelWidth: CGFloat = layout == .landscape
            ? min(840, proxy.size.width - 48)
            : proxy.size.width
        let topInset: CGFloat
        switch layout {
        case .landscape: topInset = 40
        case .portrait: topInset = min(300, proxy.size.height * 0.38)
        case .compact: topInset = min(80, proxy.size.height * 0.16)
        }
        let panelHeight = max(0, proxy.size.height - topInset)
        let radius: CGFloat = layout == .compact ? 24 : 32

        return StreamsSheetView(
            context: context,
            loader: loader,
            layout: layout,
            onClose: onClose,
            onPlay: onPlay
        )
        .frame(width: panelWidth, height: panelHeight, alignment: .top)
        .background(VesperTheme.panel)
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: radius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: radius,
                style: .continuous
            )
        )
        .position(x: proxy.size.width / 2, y: topInset + panelHeight / 2)
        .accessibilityElement(children: .contain)
    }

    private func checkVPN() {
        loader.rerank()
        if !TitlePlaybackPlanner.vpnRequired(loader.ranked), context.resumesPlaybackOnVPN,
           context.purpose == .play, !didResumeOnVPN,
           let best = StreamRowText.bestPlayable(in: loader.ranked) {
            didResumeOnVPN = true
            onPlay(best, loader.ranked)
        }
    }
}
