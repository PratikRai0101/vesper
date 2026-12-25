import SwiftUI

/// G-More / P-More: a full list with filters, sorting and further pages that
/// load as the bottom of the grid comes into view and stop when there are no
/// more.
struct MoreListView: View {
    let source: MoreListSource

    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router
    @State private var loader: MoreListLoader?
    @State private var selectedFilter: MoreListFilter = .all
    @State private var selectedSort: MoreListSort = .closest

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let margin = layout.horizontalMargin
            ZStack(alignment: .topLeading) {
                VesperTheme.pageBackground.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(source.heading)
                            .font(.system(size: layout == .compact ? 34 : 44, weight: .heavy))
                            .tracking(-1.32)
                            .lineSpacing(-2)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 108)

                        if let loader {
                            if !loader.items.isEmpty || loader.didLoad {
                                controls(loader)
                                    .padding(.top, 24)
                            }
                            content(
                                loader: loader,
                                width: proxy.size.width,
                                layout: layout,
                                margin: margin
                            )
                            .padding(.top, 26)
                        }
                    }
                    .padding(.horizontal, margin)
                    .padding(.bottom, 56)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)

                VesperRoundIconButton(
                    systemImage: "chevron.left",
                    accessibilityLabel: "Back",
                    size: VesperLayout.backButtonSize,
                    fill: .subtle,
                    iconSize: 19,
                    iconWeight: .semibold,
                    action: { router.goBack() }
                )
                .padding(.top, 26)
                .padding(.leading, 32)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .task(id: source) {
            if loader == nil {
                let created = container.makeMoreListLoader(for: source)
                loader = created
                await created.loadFirstIfNeeded()
            } else {
                await loader?.loadFirstIfNeeded()
            }
        }
    }

    // MARK: - Filters and sorting

    private func controls(_ loader: MoreListLoader) -> some View {
        let available = MoreListQuery.availableFilters(for: loader.items)
        return HStack(alignment: .center, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(available) { filter in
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

            sortMenu
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(MoreListSort.allCases) { sort in
                Button {
                    selectedSort = sort
                } label: {
                    if sort == selectedSort {
                        Label(sort.title, systemImage: "checkmark")
                    } else {
                        Text(sort.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selectedSort.title)
                    .font(.system(size: 15, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .frame(height: 44)
            .background(Capsule(style: .continuous).fill(Color.white.opacity(0.10)))
            .contentShape(Capsule(style: .continuous))
        }
        .accessibilityLabel("Sort")
        .accessibilityValue(selectedSort.title)
    }

    // MARK: - Content

    @ViewBuilder
    private func content(
        loader: MoreListLoader,
        width: CGFloat,
        layout: VesperLayoutClass,
        margin: CGFloat
    ) -> some View {
        if loader.isLoadingFirst && loader.items.isEmpty {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Loading…")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else if let error = loader.errorMessage, loader.items.isEmpty {
            VesperMessageBanner(
                tone: .error,
                message: error,
                actionTitle: "Retry",
                action: { Task { await loader.reload() } }
            )
        } else if loader.didLoad && loader.items.isEmpty {
            Text("Nothing here yet.")
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.top, 40)
        } else {
            let displayed = MoreListQuery.apply(
                filter: selectedFilter,
                sort: selectedSort,
                to: loader.items
            )
            let metrics = gridMetrics(width: width, layout: layout, margin: margin)

            if displayed.isEmpty {
                Text("Nothing here yet.")
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.top, 40)
            } else {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.fixed(metrics.cardWidth), spacing: metrics.horizontalSpacing, alignment: .top),
                        count: metrics.columns
                    ),
                    alignment: .leading,
                    spacing: metrics.verticalSpacing
                ) {
                    ForEach(displayed) { title in
                        card(title, width: metrics.cardWidth)
                            .onAppear {
                                guard title.id == displayed.last?.id else { return }
                                Task { await loader.loadMoreIfNeeded(after: title) }
                            }
                    }
                }
            }

            if loader.isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView().controlSize(.small).tint(.white.opacity(0.72))
                    Spacer()
                }
                .padding(.top, 24)
            }
            if let error = loader.errorMessage, !loader.items.isEmpty {
                VesperMessageBanner(
                    tone: .error,
                    message: error,
                    actionTitle: "Retry",
                    action: { Task { await loader.loadMore() } }
                )
                .padding(.top, 20)
            }
        }
    }

    private func card(_ title: Title, width: CGFloat) -> some View {
        let posterURL = TMDBImageURL.poster(title.posterPath, size: "w500")
        let subtitle = MoreListFormatting.subtitle(for: title)
        let posterHeight = width / VesperTheme.posterAspectRatio
        return Button {
            router.push(title)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VesperArtworkView(url: posterURL, cornerRadius: 12)
                    .frame(width: width, height: posterHeight)
                Text(title.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.top, 10)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            subtitle.isEmpty ? title.name : "\(title.name), \(subtitle)"
        )
    }

    private struct GridMetrics {
        let columns: Int
        let cardWidth: CGFloat
        let horizontalSpacing: CGFloat
        let verticalSpacing: CGFloat
    }

    private func gridMetrics(
        width: CGFloat,
        layout: VesperLayoutClass,
        margin: CGFloat
    ) -> GridMetrics {
        let contentWidth = max(0, width - margin * 2)
        let columns: Int
        let horizontalSpacing: CGFloat
        let verticalSpacing: CGFloat
        switch layout {
        case .landscape:
            columns = 6
            horizontalSpacing = 22.8
            verticalSpacing = 28
        case .portrait:
            columns = 4
            horizontalSpacing = 22
            verticalSpacing = 16
        case .compact:
            columns = contentWidth >= 540 ? 3 : 2
            horizontalSpacing = 16
            verticalSpacing = 20
        }
        let gaps = horizontalSpacing * CGFloat(max(0, columns - 1))
        let cardWidth = max(80, (contentWidth - gaps) / CGFloat(columns))
        return GridMetrics(
            columns: columns,
            cardWidth: cardWidth,
            horizontalSpacing: horizontalSpacing,
            verticalSpacing: verticalSpacing
        )
    }
}
