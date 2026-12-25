import SwiftUI

/// Full-bleed hero artwork with the Studio boards' two gradients: darker at
/// the left and fading to black at the bottom. TMDB backdrops are 16:9, so
/// the image is placed like `object-fit: cover; object-position: 50% 40%`.
struct StudioHeroBackdrop: View {
    let backdropPath: String?
    let width: CGFloat
    let height: CGFloat
    var horizontalFocus: CGFloat = 0.5

    var body: some View {
        ZStack {
            Color.black
            if let url = TMDBImageURL.backdrop(backdropPath, size: "w1280") {
                let fitted = fittedSize
                VesperCachedImage(url: url) {
                    Color.clear
                }
                .frame(width: fitted.width, height: fitted.height)
                .offset(
                    x: -(fitted.width - width) * horizontalFocus,
                    y: -(fitted.height - height) * 0.4
                )
            }

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.45), location: 0),
                    .init(color: .clear, location: 0.26),
                    .init(color: .clear, location: 0.40),
                    .init(color: .black.opacity(0.75), location: 0.78),
                    .init(color: .black, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.72), location: 0),
                    .init(color: .black.opacity(0.30), location: 0.45),
                    .init(color: .clear, location: 0.70),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .frame(width: width, height: height)
        .clipped()
    }

    /// 16:9 artwork scaled to cover the hero, like `object-fit: cover`.
    private var fittedSize: CGSize {
        let imageAspect: CGFloat = 16.0 / 9.0
        let containerAspect = max(width, 1) / max(height, 1)
        if containerAspect > imageAspect {
            return CGSize(width: width, height: width / imageAspect)
        }
        return CGSize(width: height * imageAspect, height: height)
    }
}

#Preview("Studio hero backdrop") {
    StudioHeroBackdrop(backdropPath: "/aCMT1okuiKFnyKHdCOez66rJKyT.jpg", width: 1194, height: 560)
        .background(Color.black)
}
