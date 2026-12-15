import SwiftUI

/// Full-bleed cinematic Hero carousel for the Home screen.
struct HeroSpotlightView: View {
    let titles: [Title]
    let libraryIDs: Set<String>
    let onPlay: (Title) -> Void
    let onDetails: (Title) -> Void
    let onToggleLibrary: (Title) -> Void

    @State private var selectedIndex = 0

    var body: some View {
        if titles.isEmpty {
            EmptyView()
        } else {
            ZStack(alignment: .bottomLeading) {
                TabView(selection: $selectedIndex) {
                    ForEach(Array(titles.enumerated()), id: \.element.id) { index, title in
                        page(for: title)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .frame(height: 530)
            .clipped()
            .overlay(alignment: .topTrailing) {
                if titles.count > 1 {
                    pageDots
                        .padding(.top, 18)
                        .padding(.trailing, 24)
                }
            }
            .onChange(of: titles.count) { _, count in
                if selectedIndex >= count {
                    selectedIndex = max(0, count - 1)
                }
            }
        }
    }

    private var pageDots: some View {
        HStack(spacing: 7) {
            ForEach(titles.indices, id: \.self) { index in
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedIndex = index
                    }
                } label: {
                    Capsule(style: .continuous)
                        .fill(
                            index == selectedIndex
                                ? VesperTheme.accent
                                : Color.white.opacity(0.32)
                        )
                        .frame(width: index == selectedIndex ? 20 : 7, height: 5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Featured Title \(index + 1)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.4), in: Capsule())
        .overlay(Capsule().strokeBorder(VesperTheme.borderSubtle, lineWidth: 1))
    }

    private func page(for title: Title) -> some View {
        ZStack(alignment: .bottomLeading) {
            backdrop(for: title)

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.55), location: 0.0),
                    .init(color: .clear, location: 0.34),
                    .init(color: .black.opacity(0.32), location: 0.62),
                    .init(color: .black.opacity(0.88), location: 0.86),
                    .init(color: .black, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            LinearGradient(
                colors: [.black.opacity(0.78), .clear],
                startPoint: .leading,
                endPoint: .center
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 13) {
                logoOrHeadline(for: title)

                HStack(spacing: 7) {
                    VesperBadge(
                        text: title.kind == .movie ? "Movie" : "Series",
                        tint: VesperTheme.accent
                    )
                    if let year = VesperFormat.year(from: title.releaseDate) {
                        VesperBadge(text: year)
                    }
                    if let rating = title.rating, rating > 0 {
                        VesperBadge(
                            text: String(format: "%.1f", rating),
                            systemImage: "star.fill",
                            tint: VesperTheme.warning
                        )
                    }
                    if let runtime = VesperFormat.runtime(minutes: title.runtimeMinutes) {
                        VesperBadge(text: runtime)
                    }
                    ForEach(title.genres.prefix(2), id: \.self) { genre in
                        VesperBadge(text: genre)
                    }
                }

                if !title.overview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(title.overview)
                        .font(VesperFont.body)
                        .foregroundStyle(Color.white.opacity(0.78))
                        .lineLimit(2)
                        .frame(maxWidth: 620, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Button {
                        onPlay(title)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill")
                            Text(title.kind == .series ? "Play Episode" : "Play")
                        }
                    }
                    .buttonStyle(VesperPrimaryButtonStyle())

                    Button {
                        onDetails(title)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "info.circle")
                            Text("Details")
                        }
                    }
                    .buttonStyle(VesperSecondaryButtonStyle())

                    Button {
                        onToggleLibrary(title)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: libraryIDs.contains(title.id) ? "checkmark" : "plus")
                            Text(libraryIDs.contains(title.id) ? "In Library" : "Add to Library")
                        }
                    }
                    .buttonStyle(
                        VesperSecondaryButtonStyle(
                            tint: libraryIDs.contains(title.id)
                                ? VesperTheme.accent
                                : VesperTheme.textPrimary
                        )
                    )
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
            .frame(maxWidth: 780, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @ViewBuilder
    private func logoOrHeadline(for title: Title) -> some View {
        if let logoPath = title.logoPath, let logoURL = TMDBImageURL.logo(logoPath, size: "w500") {
            AsyncImage(url: logoURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                default:
                    headline(for: title)
                }
            }
            .frame(maxWidth: 300, maxHeight: 82, alignment: .leading)
        } else {
            headline(for: title)
        }
    }

    private func headline(for title: Title) -> some View {
        Text(title.name)
            .font(VesperFont.hero(48))
            .foregroundStyle(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.55)
            .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 4)
    }

    private func backdrop(for title: Title) -> some View {
        GeometryReader { proxy in
            Group {
                if let url = TMDBImageURL.backdrop(title.backdropPath, size: "w1280")
                    ?? TMDBImageURL.poster(title.posterPath, size: "w780") {
                    AsyncImage(
                        url: url,
                        transaction: Transaction(animation: .easeInOut(duration: 0.25))
                    ) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            fallbackBackdrop(for: title)
                        }
                    }
                } else {
                    fallbackBackdrop(for: title)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
    }

    private func fallbackBackdrop(for title: Title) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    VesperTheme.surfaceElevated,
                    VesperTheme.surface,
                    .black
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: title.kind == .movie ? "film" : "tv")
                .font(.system(size: 54, weight: .thin))
                .foregroundStyle(VesperTheme.textTertiary.opacity(0.55))
        }
    }
}
