import SwiftUI

/// First launch: hello, a film library key, sources, and three favourites.
/// Every step can be skipped.
struct WelcomeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.openURL) private var openURL

    @State private var step: WelcomeStep
    @State private var backup = BackupFlow()
    @State private var sources = AddSourceFlow()
    let onFinish: () -> Void

    init(step: WelcomeStep, onFinish: @escaping () -> Void) {
        _step = State(initialValue: step)
        self.onFinish = onFinish
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = VesperLayoutClass(width: proxy.size.width)
            let insets = proxy.safeAreaInsets
            let screen = CGSize(
                width: proxy.size.width,
                height: proxy.size.height + insets.top + insets.bottom
            )
            ZStack(alignment: .topLeading) {
                VesperTheme.pageBackground.ignoresSafeArea()
                switch step {
                case .hello:
                    heroImage(layout, size: screen).offset(y: -insets.top)
                    hello(layout, size: proxy.size)
                case .filmInformation:
                    posterWall(layout, size: screen).offset(y: -insets.top)
                    filmInformation(layout, size: proxy.size)
                case .sources: chooseSources(layout, size: proxy.size)
                case .favourites:
                    WelcomeFavourites(layout: layout, size: proxy.size, onFinish: finish)
                }
                if step != .hello {
                    VesperRoundIconButton(
                        systemImage: "chevron.left",
                        accessibilityLabel: "Back",
                        size: VesperLayout.backButtonSize,
                        fill: layout == .landscape ? .subtle : .glass,
                        iconSize: 19,
                        iconWeight: .semibold
                    ) { go(to: WelcomeStep(rawValue: step.rawValue - 1) ?? .hello) }
                        .padding(.leading, layout == .compact ? 16 : 32)
                        .padding(.top, 26)
                }
            }
        }
        .addSourceSteps(sources)
        .vesperModal(isPresented: backup.candidate != nil, onDismiss: { backup.candidate = nil }) {
            if let candidate = backup.candidate {
                RestoreBackupDialog(flow: backup, summary: candidate.summary, onDone: finish)
            }
        }
        .modifier(BackupFilePanels(flow: backup))
        .preferredColorScheme(.dark)
    }

    private func go(to next: WelcomeStep) {
        WelcomeRules.save(next)
        withAnimation(.easeOut(duration: 0.25)) { step = next }
    }

    private func finish() {
        WelcomeRules.finish()
        onFinish()
    }

    // MARK: - Hello

    private func hello(_ layout: VesperLayoutClass, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image("welcome-cat")
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Vesper")
                .font(.system(size: 88, weight: .heavy))
                .tracking(-3.5)
                .foregroundStyle(.white)
                .padding(.top, 30)
                .accessibilityAddTraits(.isHeader)
            Text("Films, series and good videos. Three for tonight, and then you’re done.")
                .font(.system(size: 21))
                .lineSpacing(7)
                .foregroundStyle(VesperTheme.onDarkHero)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460, alignment: .leading)
                .padding(.top, 10)
            HStack(spacing: 12) {
                VesperPrimaryPillButton(title: "Set up") { go(to: .filmInformation) }
                VesperGlassPillButton(title: "I have a backup") { backup.isChoosing = true }
            }
            .padding(.top, 34)
            if let notice = backup.notice, notice.isProblem {
                SettingsNotice(text: notice.text, isProblem: true)
            }
        }
        .padding(.horizontal, margin(layout))
        .padding(.bottom, layout == .landscape ? 0 : 80)
        .frame(width: size.width, height: size.height, alignment: layout == .landscape ? .leading : .bottomLeading)
    }

    /// The shepherd stands beside the words in landscape and above them in
    /// portrait, wherever the picture has to be cut.
    private func heroImage(_ layout: VesperLayoutClass, size: CGSize) -> some View {
        let width = max(size.width, size.height * 1920 / 791)
        let shepherd = width * 0.4
        let wanted = size.width * (layout == .landscape ? 0.66 : 0.53)
        let left = min(0, max(size.width - width, wanted - shepherd))
        return Image("welcome-hero")
            .resizable()
            .scaledToFill()
            .frame(width: width, height: size.height)
            .offset(x: left)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .clipped()
            .overlay {
                if layout == .landscape {
                    LinearGradient(
                        stops: [
                            .init(color: VesperTheme.pageBackground.opacity(0.88), location: 0),
                            .init(color: VesperTheme.pageBackground.opacity(0.5), location: 0.36),
                            .init(color: .clear, location: 0.66)
                        ],
                        startPoint: .leading, endPoint: .trailing
                    )
                }
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: layout == .landscape ? 0.6 : 0.3),
                        .init(color: VesperTheme.pageBackground.opacity(layout == .landscape ? 0.7 : 0.96), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .accessibilityHidden(true)
    }

    // MARK: - Step 1

    private func filmInformation(_ layout: VesperLayoutClass, size: CGSize) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WelcomeHeading(
                    step: 1,
                    title: "Posters and descriptions",
                    text: "They come from TMDB, a free film library. It gives you a key, and you paste it here."
                )
                TMDBKeyField(offersPaste: true).padding(.top, 32)
                WelcomeButtons(spacing: 12) {
                    VesperPrimaryPillButton(title: "Next") { go(to: .sources) }
                    VesperGlassPillButton(title: "Get a free key") { openURL(TMDBKeyField.signUpURL) }
                    VesperQuietButton(title: "Skip, I’ll do it later") { go(to: .sources) }
                        .padding(.leading, 12)
                }
                .padding(.top, 28)
            }
            .frame(maxWidth: layout == .landscape ? 524 : 640, alignment: .leading)
            .padding(.horizontal, margin(layout))
            .padding(.top, layout == .landscape ? max(110, size.height * 0.21) : size.height * 0.54)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Posters leaning out of the page, from Blender Studio's open films.
    private func posterWall(_ layout: VesperLayoutClass, size: CGSize) -> some View {
        let isLandscape = layout == .landscape
        let columns = isLandscape
            ? [["cosmos", "spring", "bbb"], ["charge", "sprite", "eleph"]]
            : [["cosmos", "spring"], ["charge", "eleph"], ["sprite", "bbb"], ["spring", "cosmos"]]
        let width: CGFloat = isLandscape ? 230 : 210
        return HStack(alignment: .top, spacing: 18) {
            ForEach(columns.indices, id: \.self) { column in
                VStack(spacing: 18) {
                    ForEach(columns[column], id: \.self) { name in
                        Image("welcome-\(name)")
                            .resizable()
                            .scaledToFill()
                            .frame(width: width, height: width * 1.5)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .offset(y: column.isMultiple(of: 2) ? 0 : -118)
            }
        }
        .fixedSize()
        .rotationEffect(.degrees(isLandscape ? 7 : -5))
        .frame(width: size.width, height: isLandscape ? size.height : size.height * 0.55, alignment: isLandscape ? .trailing : .top)
        .offset(x: isLandscape ? 16 : 0, y: isLandscape ? 0 : -90)
        .overlay {
            if isLandscape {
                LinearGradient(
                    stops: [
                        .init(color: VesperTheme.pageBackground, location: 0.5),
                        .init(color: VesperTheme.pageBackground.opacity(0), location: 0.72)
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            } else {
                LinearGradient(
                    colors: [VesperTheme.pageBackground.opacity(0.1), VesperTheme.pageBackground],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Step 2

    private func chooseSources(_ layout: VesperLayoutClass, size: CGSize) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WelcomeHeading(
                    step: 2,
                    title: "Where should Vesper look?",
                    text: "Vesper plays what your sources find. Bring the ones you already use. Blender Studio’s free films are already in."
                )
                SourceWays(flow: sources, spacing: 18).padding(.top, 36)
                if let added = addedText {
                    SettingsNotice(text: added)
                }
                WelcomeButtons(spacing: 12) {
                    VesperPrimaryPillButton(title: "Next") { go(to: .favourites) }
                    if addedText == nil {
                        VesperQuietButton(title: "Skip, I’ll do it later") { go(to: .favourites) }
                            .padding(.leading, 12)
                    }
                }
                .padding(.top, 34)
            }
            .padding(.horizontal, margin(layout))
            .padding(.top, layout == .landscape ? max(100, size.height * 0.176) : size.height * 0.15)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var addedText: String? {
        let manager = container.profileManager
        let names = manager.addons.map(\.name) + manager.pluginRepositories.map(\.name)
        guard !names.isEmpty else { return nil }
        return names.count > 3 ? "\(names.count) sources are in." : "\(names.formatted(.list(type: .and))) \(names.count == 1 ? "is" : "are") in."
    }

    private func margin(_ layout: VesperLayoutClass) -> CGFloat { WelcomeLayout.margin(layout) }
}

enum WelcomeLayout {
    static func margin(_ layout: VesperLayoutClass) -> CGFloat {
        switch layout {
        case .landscape: return 72
        case .portrait: return 56
        case .compact: return 24
        }
    }
}

struct WelcomeHeading: View {
    let step: Int
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Step \(step) of 3")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(VesperTheme.textSecondary)
            Text(title)
                .font(.system(size: 48, weight: .heavy))
                .tracking(-1.6)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.system(size: 18))
                .lineSpacing(6)
                .foregroundStyle(VesperTheme.onDarkBody)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
        }
    }
}

/// Buttons in a row that fall under each other when the window is narrow.
struct WelcomeButtons<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) { content }
            VStack(alignment: .leading, spacing: spacing) { content }
        }
    }
}

// MARK: - Step 3

private struct WelcomeFavourites: View {
    @Environment(AppContainer.self) private var container
    let layout: VesperLayoutClass
    let size: CGSize
    let onFinish: () -> Void

    @State private var offered: [Title] = []
    @State private var found: [Title] = []
    @State private var picked: [Title] = []
    @State private var query = ""
    @State private var isLoading = true
    @State private var isSearching = false
    @State private var isSaving = false

    private var isShowingSearch: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var shown: [Title] { isShowingSearch ? found : offered }

    private var posterWidth: CGFloat {
        let room = size.width - WelcomeLayout.margin(layout) * 2
        let (count, gap): (CGFloat, CGFloat) = switch layout {
        case .landscape: (6, 20)
        case .portrait: (3, 24)
        case .compact: (2, 16)
        }
        return max(120, ((room - gap * (count - 1)) / count).rounded(.down))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                WelcomeHeading(step: 3, title: "Pick three you love", text: "Your first evening starts from these.")
                posters.padding(.top, layout == .landscape ? 44 : 36)
                searchField.padding(.top, 32)
                HStack(spacing: 24) {
                    if picked.isEmpty {
                        VesperGlassPillButton(title: "Skip this", action: onFinish)
                    } else {
                        VesperPrimaryPillButton(title: "Show me tonight", action: save)
                            .disabled(isSaving)
                    }
                    Text(WelcomePicks.countText(picked.count))
                        .font(.system(size: 16))
                        .foregroundStyle(VesperTheme.textSecondary)
                }
                .padding(.top, 34)
            }
            .padding(.horizontal, WelcomeLayout.margin(layout))
            .padding(.top, layout == .landscape ? max(90, size.height * 0.147) : 118)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .task {
            guard offered.isEmpty else { return }
            offered = await WelcomePicks.load(from: container)
            isLoading = false
        }
        .task(id: query) { await search() }
    }

    // MARK: - Posters

    @ViewBuilder
    private var posters: some View {
        let height = posterWidth * 1.5
        let rows = layout == .landscape ? 1 : 2
        let rowGap: CGFloat = 31
        let isBusy = isShowingSearch ? isSearching && found.isEmpty : isLoading
        if isBusy || !shown.isEmpty {
            ScrollView(.horizontal) {
                LazyHGrid(
                    rows: Array(repeating: GridItem(.fixed(height), spacing: rowGap), count: rows),
                    spacing: layout == .landscape ? 20 : 24
                ) {
                    if isBusy {
                        ForEach(0..<6, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(VesperTheme.placeholderFill)
                                .frame(width: posterWidth, height: height)
                        }
                    } else {
                        ForEach(shown) { poster($0, height: height) }
                    }
                }
                .padding(.horizontal, WelcomeLayout.margin(layout))
                .padding(.vertical, 5)
            }
            .scrollIndicators(.hidden)
            .frame(height: height * CGFloat(rows) + rowGap * CGFloat(rows - 1) + 10)
            .padding(.horizontal, -WelcomeLayout.margin(layout))
        } else {
            Text(isShowingSearch ? "Nothing with that name." : "The film libraries aren’t answering right now. You can skip this; Vesper learns as you watch.")
                .font(.system(size: 17))
                .foregroundStyle(VesperTheme.onDarkBody)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 80, alignment: .leading)
        }
    }

    private func poster(_ title: Title, height: CGFloat) -> some View {
        let isPicked = picked.contains { $0.id == title.id }
        return Button {
            toggle(title)
        } label: {
            AsyncPosterImage(path: title.posterPath, cornerRadius: 16)
                .frame(width: posterWidth, height: height)
                .overlay {
                    if isPicked {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(.white, lineWidth: 4)
                            .padding(-4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isPicked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(.white))
                            .padding(10)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func toggle(_ title: Title) {
        withAnimation(.easeOut(duration: 0.15)) {
            if let index = picked.firstIndex(where: { $0.id == title.id }) {
                picked.remove(at: index)
                return
            }
            picked.append(title)
            // A searched Title joins the row, so it stays in sight.
            if isShowingSearch {
                offered.removeAll { $0.id == title.id }
                offered.insert(title, at: 0)
                query = ""
            }
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(VesperTheme.textSecondary)
            TextField(
                "",
                text: $query,
                prompt: Text("Not here? Search for it").foregroundStyle(VesperTheme.textSecondary)
            )
            .font(.system(size: 17))
            .foregroundStyle(.white)
            .tint(VesperTheme.accent)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .accessibilityLabel("Search for a film or series")
            if isSearching { ProgressView().controlSize(.small).tint(VesperTheme.accent) }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(VesperTheme.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
                .padding(.trailing, -14)
            }
        }
        .padding(.horizontal, 24)
        .frame(minHeight: 54)
        .background(Capsule(style: .continuous).fill(VesperTheme.fieldFill))
    }

    private func search() async {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        guard wanted.count > 1 else {
            found = []
            isSearching = false
            return
        }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let results = await WelcomePicks.search(wanted, in: container)
        guard !Task.isCancelled else { return }
        found = results
        isSearching = false
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            for title in picked {
                _ = try? await container.profileManager.setRecommendationFeedback(.liked, for: title)
            }
            onFinish()
        }
    }
}
