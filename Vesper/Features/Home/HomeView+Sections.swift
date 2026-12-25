import SwiftUI

extension HomeView {
    // MARK: - Sections

    @ViewBuilder
    func threeRow(layout: VesperLayoutClass, isOffline: Bool) -> some View {
        let picks = isOffline ? offlinePicks : (deck?.current ?? [])
        let selectedID = isOffline ? selectedOfflinePickID : selectedPickID
        let items = picks.map { pick in
            VesperThreeItem(
                id: pick.id,
                imageURL: pick.rowImageURL,
                eyebrow: pick.eyebrow,
                title: pick.title.name,
                progress: pick.kind == .finish ? pick.progress : nil,
                isSelected: pick.id == selectedID,
                accessibilityLabel: pick.accessibilityLabel
            )
        }
        VesperThreeRow(
            title: isOffline ? "Three ready without internet" : "Three for tonight",
            items: items,
            layout: layout,
            showsOthersButton: !isOffline && (deck?.canShowOthers ?? false),
            onSelect: { item in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) {
                    if isOffline {
                        selectedOfflinePickID = item.id
                    } else {
                        selectedPickID = item.id
                    }
                }
            },
            onShowOthers: isOffline ? nil : { showThreeOthers() }
        )
    }

    @ViewBuilder
    func shelvesSection(layout: VesperLayoutClass) -> some View {
        let personal = personalShelves
        let discovery = discoveryShelves
        VStack(alignment: .leading, spacing: 40) {
            if !personal.isEmpty {
                ForEach(personal) { shelf in
                    let items = shelf.items.map { item in
                        VesperPosterItem(
                            id: item.identity.key,
                            imageURL: TMDBImageURL.poster(item.title.posterPath, size: "w500"),
                            title: item.title.name
                        )
                    }
                    HomePosterRail(title: shelf.title, items: items, layout: layout) { item in
                        if let ranked = shelf.items.first(where: { $0.identity.key == item.id }) {
                            router.push(ranked.title)
                        }
                    }
                }
            } else {
                ForEach(discovery) { shelf in
                    let items = shelf.titles.map { title in
                        VesperPosterItem(
                            id: title.id,
                            imageURL: TMDBImageURL.poster(title.posterPath, size: "w500"),
                            title: title.name
                        )
                    }
                    HomePosterRail(
                        title: shelf.title,
                        items: items,
                        layout: layout,
                        showsArrow: true,
                        onHeadingTap: { router.openMore(.homeShelf(id: shelf.id, title: shelf.title)) }
                    ) { item in
                        if let title = shelf.titles.first(where: { $0.id == item.id }) {
                            router.push(title)
                        }
                    }
                }
            }

            if !stremioLoader.shelves.isEmpty {
                ForEach(stremioLoader.shelves) { shelf in
                    let items = shelf.items.map { preview in
                        VesperPosterItem(
                            id: preview.id,
                            imageURL: preview.poster,
                            title: preview.name,
                            subtitle: preview.releaseInfo
                        )
                    }
                    HomePosterRail(title: shelf.title, items: items, layout: layout) { item in
                        if let preview = shelf.items.first(where: { $0.id == item.id }) {
                            openStremioPreview(preview, shelf: shelf)
                        }
                    }
                }
            }

            if manager.settings.blenderStudioEnabled {
                StudioLandscapeShelf(
                    title: "Free from Blender Studio",
                    items: BlenderStudioCatalog.homeShelfItems,
                    layout: layout,
                    showsArrow: true,
                    onHeadingTap: { router.openStudio() },
                    onSelect: { item in openBlenderShelfItem(item) }
                )
            }
        }
    }

    func openBlenderShelfItem(_ item: BlenderStudioShelfItem) {
        switch item.destination {
        case .film(let film):
            router.push(BlenderStudioCatalog.title(for: film))
        case .series(let series):
            router.openStudioSeries(series.id)
        }
    }

    var emptyState: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = feedLoader.errorMessage {
                VesperMessageBanner(
                    tone: .error,
                    message: error,
                    actionTitle: "Retry",
                    action: { Task { await refreshAll() } }
                )
            }
            VesperEmptyState(
                systemImage: "film.stack",
                title: "Nothing here yet",
                message: hasTMDBKey
                    ? "Check your connection and pull to refresh, or install a Stremio Catalog Addon in Sources."
                    : "Add your free TMDB API key in Settings to unlock discovery & metadata, or pull to refresh to try Cinemeta.",
                actionTitle: hasTMDBKey ? nil : "Open Settings",
                action: hasTMDBKey ? nil : { router.openSettings(.filmInformation) }
            )
        }
    }

    var offlineEmptyState: some View {
        VesperEmptyState(
            systemImage: "wifi.slash",
            title: "No internet",
            message: "Nothing is saved on this iPad yet. Download something while you're online and it will wait here.",
            actionTitle: "Open Downloads",
            action: { router.open(.downloads) }
        )
    }
}
