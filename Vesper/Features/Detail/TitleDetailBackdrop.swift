import SwiftUI

/// Full-bleed artwork and the board's darkening gradients behind the film and
/// series hero.
struct TitleDetailBackdropView: View {
    let title: Title
    let layout: VesperLayoutClass
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack {
            Color.black
            artwork
            verticalShade
            horizontalShade
        }
        .frame(width: width, height: height)
        .clipped()
        .accessibilityHidden(true)
    }

    private var imageURL: URL? {
        TMDBImageURL.backdrop(title.backdropPath, size: "w1280")
            ?? TMDBImageURL.poster(title.posterPath, size: "w780")
    }

    private var imageAlignment: Alignment {
        switch (layout, title.kind) {
        case (.landscape, .movie): return .leading
        case (.landscape, .series): return .trailing
        default: return .center
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let url = imageURL {
            VesperCachedImage(url: url, contentMode: .fill, alignment: imageAlignment) {
                fallbackArtwork
            }
            .frame(width: width, height: height)
            .clipped()
        } else {
            fallbackArtwork
                .frame(width: width, height: height)
        }
    }

    private var fallbackArtwork: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, VesperTheme.panel, .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: title.kind == .movie ? "film" : "tv")
                .font(.system(size: 54, weight: .thin))
                .foregroundStyle(VesperTheme.textTertiary.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var verticalShade: some View {
        let stops: [Gradient.Stop]
        switch (layout, title.kind) {
        case (.landscape, .movie):
            stops = [
                .init(color: .black.opacity(0.30), location: 0.00),
                .init(color: .clear, location: 0.24),
                .init(color: .clear, location: 0.46),
                .init(color: .black.opacity(0.70), location: 0.80),
                .init(color: .black, location: 1.00)
            ]
        case (.landscape, .series):
            stops = [
                .init(color: .black.opacity(0.20), location: 0.00),
                .init(color: .clear, location: 0.25),
                .init(color: .clear, location: 0.40),
                .init(color: .black.opacity(0.72), location: 0.76),
                .init(color: .black, location: 0.97)
            ]
        default:
            stops = [
                .init(color: .black.opacity(0.36), location: 0.00),
                .init(color: .clear, location: 0.20),
                .init(color: .clear, location: 0.42),
                .init(color: .black.opacity(0.72), location: 0.70),
                .init(color: .black, location: 0.97)
            ]
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    private var horizontalShade: some View {
        let stops: [Gradient.Stop]
        switch (layout, title.kind) {
        case (.landscape, .movie):
            stops = [
                .init(color: .black.opacity(0.74), location: 0.00),
                .init(color: .black.opacity(0.46), location: 0.34),
                .init(color: .clear, location: 0.60)
            ]
        case (.landscape, .series):
            stops = [
                .init(color: .black, location: 0.00),
                .init(color: .black, location: 0.20),
                .init(color: .black.opacity(0.62), location: 0.34),
                .init(color: .clear, location: 0.58)
            ]
        default:
            stops = [
                .init(color: .black.opacity(0.66), location: 0.00),
                .init(color: .black.opacity(0.40), location: 0.32),
                .init(color: .clear, location: 0.58)
            ]
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }
}
