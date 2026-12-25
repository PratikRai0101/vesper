import SwiftUI

/// Hero text and controls for the film and series pages: logo/title, one line
/// of facts, short overview, Play/Resume, Trailer (film), +, love, download,
/// more menu, and the quiet Stream line with "Change".
struct TitleDetailHeroView: View {
    let title: Title
    let details: TitleDetails?
    let layout: VesperLayoutClass
    let facts: String
    let primaryTitle: String
    let isAggregating: Bool
    let trailerAvailable: Bool
    let isInLibrary: Bool
    let libraryBusy: Bool
    let feedback: RecommendationFeedbackKind?
    let statusText: String

    let onPlay: () -> Void
    let onTrailer: () -> Void
    let onLibrary: () -> Void
    let onLove: () -> Void
    let onNotForMe: () -> Void
    let onDownload: () -> Void
    let onChange: () -> Void

    private var margin: CGFloat {
        layout.horizontalMargin
    }

    private var contentTop: CGFloat {
        switch (layout, title.kind) {
        case (.landscape, .movie): return 206
        case (.landscape, .series): return 190
        case (.portrait, .movie): return 318
        case (.portrait, .series): return 330
        case (.compact, _): return 148
        }
    }

    private var blockHeight: CGFloat {
        switch (layout, title.kind) {
        case (.landscape, .movie): return 660
        case (.landscape, .series): return 518
        case (.portrait, .movie): return 740
        case (.portrait, .series): return 690
        case (.compact, _): return 430
        }
    }

    private var titleSize: CGFloat {
        switch layout {
        case .landscape: return title.kind == .series ? 76 : 72
        case .portrait: return title.kind == .series ? 80 : 72
        case .compact: return 46
        }
    }

    private var overviewWidth: CGFloat {
        switch layout {
        case .landscape: return title.kind == .series ? 440 : 410
        case .portrait: return 420
        case .compact: return .infinity
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            logoOrHeadline

            if !facts.isEmpty {
                Text(facts)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !overviewText.isEmpty {
                Text(overviewText)
                    .font(.system(size: 17))
                    .lineSpacing(4)
                    .foregroundStyle(title.kind == .series ? Color.white.opacity(0.88) : Color.white)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: layout == .compact ? .infinity : overviewWidth, alignment: .leading)
            }

            actions
                .padding(.top, 6)

            Button(action: onChange) {
                HStack(spacing: 10) {
                    Text(statusText)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.80))
                    Text("Change")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(minHeight: VesperLayout.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(statusText), Change")
            .accessibilityHint("Opens the stream page")
        }
        .padding(.top, contentTop)
        .padding(.leading, margin)
        .padding(.trailing, layout == .compact ? margin : 0)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, minHeight: blockHeight, alignment: .topLeading)
    }

    private var overviewText: String {
        title.overview.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Title or logo

    @ViewBuilder
    private var logoOrHeadline: some View {
        if let logoPath = details?.logoPath ?? title.logoPath,
           let logoURL = TMDBImageURL.logo(logoPath, size: "w500") {
            AsyncImage(url: logoURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: layout == .compact ? 280 : 470, maxHeight: layout == .compact ? 90 : 150, alignment: .leading)
                        .accessibilityLabel(title.name)
                default:
                    headline
                }
            }
        } else {
            headline
        }
    }

    private var headline: some View {
        Text(title.name)
            .font(.system(size: titleSize, weight: .heavy))
            .tracking(-1.6)
            .lineSpacing(-6)
            .foregroundStyle(.white)
            .lineLimit(3)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: layout == .compact ? .infinity : 560, alignment: .leading)
            .shadow(color: .black.opacity(0.35), radius: 12, x: 0, y: 4)
    }

    // MARK: - Actions

    @ViewBuilder
    private var actions: some View {
        if layout == .compact {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    playButton
                    if showsTrailerButton { trailerButton }
                }
                HStack(spacing: 12) {
                    roundButtons
                }
            }
        } else {
            HStack(spacing: 12) {
                playButton
                if showsTrailerButton { trailerButton }
                roundButtons
            }
        }
    }

    private var showsTrailerButton: Bool {
        trailerAvailable && title.kind == .movie
    }

    private var playButton: some View {
        Button(action: onPlay) {
            HStack(spacing: 10) {
                if isAggregating {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.black)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 21, weight: .bold))
                        .frame(width: 22, height: 22)
                }
                Text(primaryTitle)
            }
        }
        .buttonStyle(
            VesperWhitePillButtonStyle(trailingPadding: 30, leadingPadding: 26)
        )
        .disabled(isAggregating)
        .accessibilityLabel(primaryTitle)
    }

    private var trailerButton: some View {
        Button("Trailer", action: onTrailer)
            .buttonStyle(VesperGlassPillButtonStyle())
            .accessibilityLabel("Trailer")
    }

    @ViewBuilder
    private var roundButtons: some View {
        HeroRoundButton(
            systemImage: isInLibrary ? "checkmark" : "plus",
            accessibilityLabel: isInLibrary ? "Remove from Library" : "Add to Library",
            isBusy: libraryBusy,
            isSelected: isInLibrary,
            activeTint: .white,
            action: onLibrary
        )
        HeroRoundButton(
            systemImage: feedback == .liked ? "heart.fill" : "heart",
            accessibilityLabel: "Love it",
            isSelected: feedback == .liked,
            activeTint: VesperTheme.accent,
            action: onLove
        )
        HeroRoundButton(
            systemImage: "arrow.down.to.line",
            accessibilityLabel: "Download",
            action: onDownload
        )
        moreMenu
    }

    private var moreMenu: some View {
        Menu {
            Button {
                onLove()
            } label: {
                Label(
                    feedback == .liked ? "Loved it" : "Love it",
                    systemImage: feedback == .liked ? "heart.fill" : "heart"
                )
            }
            Button {
                onNotForMe()
            } label: {
                Label(
                    feedback == .disliked ? "Not for me (selected)" : "Not for me",
                    systemImage: "hand.thumbsdown"
                )
            }
            if trailerAvailable && title.kind == .series {
                Divider()
                Button {
                    onTrailer()
                } label: {
                    Label("Trailer", systemImage: "play.rectangle")
                }
            }
        } label: {
            HeroRoundLabel(systemImage: "ellipsis", isSelected: false, activeTint: .white, iconWeight: .bold)
        }
        .accessibilityLabel("More")
        .accessibilityHint("Love it, Not for me, and Trailer")
    }
}

private struct HeroRoundButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var isBusy: Bool = false
    var isSelected: Bool = false
    var activeTint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                    .frame(width: 54, height: 54)
                    .background { VesperGlassBackground(shape: Circle()) }
            } else {
                HeroRoundLabel(
                    systemImage: systemImage,
                    isSelected: isSelected,
                    activeTint: activeTint
                )
            }
        }
        .buttonStyle(.plain)
        .frame(minWidth: VesperLayout.minTapTarget, minHeight: VesperLayout.minTapTarget)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct HeroRoundLabel: View {
    let systemImage: String
    let isSelected: Bool
    let activeTint: Color
    var iconWeight: Font.Weight = .medium

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 22, weight: iconWeight))
            .foregroundStyle(isSelected ? activeTint : Color.white)
            .frame(width: VesperLayout.iconButtonSize, height: VesperLayout.iconButtonSize)
            .background { VesperGlassBackground(shape: Circle()) }
            .contentShape(Circle())
    }
}
