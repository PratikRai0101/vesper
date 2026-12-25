import SwiftUI

/// Full-bleed hero stage: crossfades the selected pick's backdrop and content.
/// Landscape and portrait sizes come straight from the Main / A-Home boards.
struct HomeHeroStage: View {
    let picks: [TonightPick]
    let selectedID: String?
    let layout: VesperLayoutClass
    let width: CGFloat
    let backdropHeight: CGFloat
    let contentHeight: CGFloat
    let isInLibrary: Bool
    let isOffline: Bool
    let reduceMotion: Bool
    let onPlay: (TonightPick) -> Void
    let onToggleLibrary: (TonightPick) -> Void
    let onDetails: (TonightPick) -> Void

    private var animation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.45)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                ForEach(picks) { pick in
                    HomeHeroBackdrop(url: pick.heroBackdropURL, width: width, height: backdropHeight)
                        .opacity(pick.id == selectedID ? 1 : 0)
                        .transition(.opacity)
                }
            }
            .frame(width: width, height: backdropHeight, alignment: .top)
            .clipped()

            heroGradients
                .frame(width: width, height: backdropHeight)

            ZStack(alignment: .bottomLeading) {
                ForEach(picks) { pick in
                    HomeHeroContent(
                        pick: pick,
                        layout: layout,
                        isInLibrary: isInLibrary,
                        isOffline: isOffline,
                        logoWidth: min(width - layout.horizontalMargin * 2, 420),
                        onPlay: { onPlay(pick) },
                        onToggleLibrary: { onToggleLibrary(pick) },
                        onDetails: { onDetails(pick) }
                    )
                    .padding(.horizontal, layout.horizontalMargin)
                    .frame(width: width, height: contentHeight, alignment: .bottomLeading)
                    .opacity(pick.id == selectedID ? 1 : 0)
                    .allowsHitTesting(pick.id == selectedID)
                    .accessibilityHidden(pick.id != selectedID)
                    .transition(.opacity)
                }
            }
            .frame(width: width, height: backdropHeight, alignment: .top)
        }
        .frame(width: width, height: backdropHeight, alignment: .top)
        .animation(animation, value: selectedID)
        .animation(animation, value: picks.map(\.id))
    }

    private var heroGradients: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.36), location: 0.0),
                    .init(color: Color.clear, location: 0.20),
                    .init(color: Color.clear, location: 0.42),
                    .init(color: Color.black.opacity(0.72), location: 0.70),
                    .init(color: Color.black, location: 0.97),
                    .init(color: Color.black, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.66), location: 0.0),
                    .init(color: Color.black.opacity(0.40), location: 0.32),
                    .init(color: Color.clear, location: 0.58)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .allowsHitTesting(false)
    }
}

private struct HomeHeroBackdrop: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, .black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let url {
                VesperCachedImage(url: url) {
                    Color.clear
                }
                .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }
}

private struct HomeHeroContent: View {
    let pick: TonightPick
    let layout: VesperLayoutClass
    let isInLibrary: Bool
    let isOffline: Bool
    let logoWidth: CGFloat
    let onPlay: () -> Void
    let onToggleLibrary: () -> Void
    let onDetails: () -> Void

    private var titleSize: CGFloat {
        layout == .compact ? 44 : 66
    }

    private var logoHeight: CGFloat {
        layout == .compact ? 68 : 104
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isOffline {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 16, weight: .semibold))
                    Text("No internet. These are on your iPad.")
                        .font(.system(size: 16, weight: .semibold))
                }
                .foregroundStyle(.white)
            }

            logoOrTitle

            Text(pick.heroSubline)
                .font(VesperFont.heroSubline)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            Text(pick.heroSentence)
                .font(VesperFont.heroSentence)
                .lineSpacing(4)
                .foregroundStyle(VesperTheme.onDarkHero)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380, alignment: .leading)

            HStack(spacing: 12) {
                VesperPrimaryPillButton(
                    title: primaryTitle,
                    systemImage: "play.fill",
                    action: onPlay
                )
                VesperRoundIconButton(
                    systemImage: isInLibrary ? "checkmark" : "plus",
                    accessibilityLabel: isInLibrary ? "Remove from Library" : "Add to Library",
                    action: onToggleLibrary
                )
                VesperRoundIconButton(
                    systemImage: "info.circle",
                    accessibilityLabel: "Details",
                    action: onDetails
                )
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private var primaryTitle: String {
        pick.kind == .finish ? "Resume" : "Play"
    }

    @ViewBuilder
    private var logoOrTitle: some View {
        if let logoPath = pick.title.logoPath,
           let logoURL = TMDBImageURL.logo(logoPath, size: "w500") {
            VesperCachedImage(
                url: logoURL,
                contentMode: .fit,
                alignment: .leading
            ) {
                // Shrinks to fit the logo's place, which cuts off the rest.
                fallbackTitle(lineLimit: 2, minimumScale: 0.3)
            }
            .frame(width: max(120, logoWidth), height: logoHeight, alignment: .leading)
        } else {
            fallbackTitle(lineLimit: 2, minimumScale: 0.55)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fallbackTitle(lineLimit: Int, minimumScale: CGFloat) -> some View {
        Text(pick.title.name)
            .font(.system(size: titleSize, weight: .heavy))
            .foregroundStyle(.white)
            .lineLimit(lineLimit)
            .minimumScaleFactor(minimumScale)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: 470, alignment: .leading)
            .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 4)
    }
}

#Preview("Hero") {
    let spring = TonightPick(
        id: "finish:1",
        kind: .finish,
        title: Title(
            tmdbID: 1,
            name: "Spring",
            kind: .movie,
            overview: "A girl plants a seed.",
            releaseDate: "2019-04-01",
            genres: ["Animation"],
            runtimeMinutes: 8
        ),
        progress: 0.36,
        positionSeconds: 172.8,
        durationSeconds: 480
    )
    ZStack(alignment: .top) {
        VesperTheme.pageBackground.ignoresSafeArea()
        HomeHeroStage(
            picks: [spring],
            selectedID: spring.id,
            layout: .landscape,
            width: 900,
            backdropHeight: 640,
            contentHeight: 430,
            isInLibrary: false,
            isOffline: false,
            reduceMotion: true,
            onPlay: { _ in },
            onToggleLibrary: { _ in },
            onDetails: { _ in }
        )
    }
    .frame(width: 900, height: 640)
}
