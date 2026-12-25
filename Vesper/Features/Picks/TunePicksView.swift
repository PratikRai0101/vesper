import SwiftUI

/// What Picks are made of, for the viewer to change.
struct TunePicksView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var isAdding = false
    @State private var before: PicksState?
    @State private var showsAllChannels = false

    private var picks: PicksModel { container.picks }

    var body: some View {
        VesperPage(onBack: { router.goBack() }, topInset: 104) { layout, _ in
            Group {
                if layout == .landscape {
                    HStack(alignment: .top, spacing: 80) {
                        VStack(alignment: .leading, spacing: 0) { heading; themes }
                            .frame(maxWidth: 520)
                        VStack(alignment: .leading, spacing: 44) { channels; leftOut; yourData }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 68)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 44) {
                        VStack(alignment: .leading, spacing: 0) { heading; themes }
                        channels
                        if layout == .portrait {
                            HStack(alignment: .top, spacing: 40) {
                                leftOut.frame(maxWidth: .infinity, alignment: .leading)
                                yourData.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            leftOut
                            yourData
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, layout.horizontalMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .vesperModal(isPresented: isAdding, onDismiss: { isAdding = false }) {
            AddPickChannelCard { isAdding = false }
        }
        .onAppear { before = before ?? picks.state }
        .onDisappear(perform: applyChanges)
    }

    /// Today's page follows a change at once. Coming back from "What Vesper
    /// knows" or doing nothing changes nothing.
    private func applyChanges() {
        guard !router.path.contains(.tunePicks), let before else { return }
        let now = picks.state
        guard before.amounts != now.amounts
            || before.removedChannelIDs != now.removedChannelIDs
            || before.addedChannels != now.addedChannels else { return }
        Task { await picks.chooseAgain() }
    }

    @ViewBuilder
    private var heading: some View {
        Text("Tune my picks")
            .font(VesperFont.pageTitle)
            .tracking(-1.3)
            .accessibilityAddTraits(.isHeader)
        Text("Vesper learns from what you finish, save and skip. Change anything it got wrong.")
            .font(.system(size: 17))
            .lineSpacing(4)
            .foregroundStyle(Color.white.opacity(0.76))
            .frame(maxWidth: 520, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .padding(.bottom, 30)
    }

    // MARK: - Themes

    private var themes: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(PickTheme.allCases, id: \.self) { theme in
                ViewThatFits(in: .horizontal) {
                    HStack {
                        name(of: theme)
                        Spacer(minLength: 8)
                        choice(for: theme)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        name(of: theme)
                        choice(for: theme)
                    }
                    .padding(.vertical, 12)
                }
                .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(VesperTheme.divider).frame(height: 1) }
            }
            Text("Two picks a day come from outside these, so it never gets narrow.")
                .font(VesperFont.listSub)
                .lineSpacing(4)
                .foregroundStyle(Color.white.opacity(0.7))
                .padding(.top, 20)
        }
    }

    private func name(of theme: PickTheme) -> some View {
        Text(theme.name).font(VesperFont.listTitle).lineLimit(1)
    }

    private func choice(for theme: PickTheme) -> some View {
        HStack(spacing: 0) {
            ForEach(PickAmount.allCases, id: \.self) { amount in
                let isSelected = picks.state.amount(of: theme) == amount
                Button {
                    picks.change { $0.amounts[theme.rawValue] = amount }
                } label: {
                    Text(amount.name)
                        .font(VesperFont.chip)
                        .foregroundStyle(isSelected ? .black : .white)
                        .frame(width: 84, height: 44)
                        .background(Capsule(style: .continuous).fill(isSelected ? .white : .clear))
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(theme.name), \(amount.name)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule(style: .continuous).fill(VesperTheme.chipFill))
        .fixedSize()
    }

    // MARK: - Channels

    private var channels: some View {
        let all = picks.state.channelsByMix
        // Two more would not be worth a button.
        let shown = showsAllChannels || all.count <= 14 ? all : Array(all.prefix(12))
        return VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Channels it picks from")
            FlowLayout(spacing: 10) {
                ForEach(shown) { channel in
                    Button {
                        picks.change { $0.removeChannel(channel.id) }
                    } label: {
                        HStack(spacing: 9) {
                            Text(channel.name).lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                        .font(VesperFont.chip)
                        .padding(.leading, 18)
                        .padding(.trailing, 14)
                        .frame(height: 44)
                        .background(Capsule(style: .continuous).fill(VesperTheme.border))
                        .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(channel.name)")
                }
                if shown.count < all.count {
                    Button {
                        withAnimation(.easeOut(duration: 0.25)) { showsAllChannels = true }
                    } label: {
                        Text("Show all \(all.count)")
                            .font(VesperFont.chip)
                            .foregroundStyle(Color.white.opacity(0.8))
                            .padding(.horizontal, 14)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button { isAdding = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus").font(.system(size: 14, weight: .bold))
                        Text("Add a channel")
                    }
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.leading, 16)
                    .padding(.trailing, 20)
                    .frame(height: 44)
                    .background(Capsule(style: .continuous).fill(.white))
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var leftOut: some View {
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Always left out")
            Text("Shorts, livestreams, gameplay, full courses, tool updates and shouty titles.")
                .font(.system(size: 17))
                .lineSpacing(6)
                .foregroundStyle(Color.white.opacity(0.86))
        }
    }

    private var yourData: some View {
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "Your data")
            Text("Everything learned here stays on this iPad.")
                .font(.system(size: 17))
                .foregroundStyle(Color.white.opacity(0.86))
            PicksQuietPill(title: "See what Vesper knows") { router.path.append(.picksKnowledge) }
                .padding(.top, 4)
        }
    }
}

/// Wraps chips onto as many lines as they need.
private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = place(subviews, width: width)
        return CGSize(width: rows.map(\.maxX).max() ?? 0, height: rows.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, width: bounds.width)) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            defer {
                x += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// "Add a channel": a link or a name, and what it is mostly about.
private struct AddPickChannelCard: View {
    @Environment(AppContainer.self) private var container
    let onClose: () -> Void

    @State private var text = ""
    @State private var isLooking = false
    @State private var problem: String?
    @State private var found: PickChannel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(found?.name ?? "Add a channel")
                    .font(VesperFont.sheetTitle)
                    .tracking(-0.8)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                VesperRoundIconButton(
                    systemImage: "xmark",
                    accessibilityLabel: "Close",
                    size: 48,
                    fill: .subtle,
                    iconSize: 16,
                    iconWeight: .bold,
                    action: onClose
                )
            }
            if let found {
                themeChoice(found)
            } else {
                search
            }
        }
        .foregroundStyle(.white)
        .padding(36)
        .frame(maxWidth: VesperLayout.sheetWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(VesperTheme.sheet))
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Paste a link to the channel or any of its videos, or type its @name.")
                .font(.system(size: 17))
                .lineSpacing(4)
                .foregroundStyle(Color.white.opacity(0.76))
                .padding(.top, 8)
                .padding(.bottom, 24)
            HStack(spacing: 12) {
                VesperTextField(
                    placeholder: "@name or link",
                    text: $text,
                    keyboardType: .webSearch,
                    isInvalid: problem != nil
                )
                .onSubmit(look)
                VesperPasteButton { pasted in
                    text = pasted
                    look()
                }
            }
            if let problem {
                Text(problem)
                    .font(VesperFont.listSub)
                    .foregroundStyle(VesperTheme.danger)
                    .padding(.top, 10)
            }
            VesperWideButton(title: "Find channel", isBusy: isLooking, action: look)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding(.top, 24)
        }
    }

    private func themeChoice(_ channel: PickChannel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Added. What is it mostly about?")
                .font(.system(size: 17))
                .foregroundStyle(Color.white.opacity(0.76))
                .padding(.top, 8)
                .padding(.bottom, 20)
            ForEach(PickTheme.allCases, id: \.self) { theme in
                Button {
                    var chosen = channel
                    chosen.theme = theme
                    found = chosen
                    container.picks.change { $0.addChannel(chosen) }
                } label: {
                    HStack {
                        Text(theme.name).font(VesperFont.listTitle)
                        Spacer()
                        if channel.theme == theme {
                            Image(systemName: "checkmark").font(.system(size: 17, weight: .bold))
                        }
                    }
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { Rectangle().fill(VesperTheme.divider).frame(height: 1) }
                .accessibilityAddTraits(channel.theme == theme ? .isSelected : [])
            }
            VesperWideButton(title: "Done", action: onClose).padding(.top, 20)
        }
    }

    private func look() {
        guard !isLooking else { return }
        isLooking = true
        problem = nil
        Task {
            defer { isLooking = false }
            do {
                let channel = try await container.picks.addChannel(text)
                if PickChannels.starters.contains(where: { $0.id == channel.id }) {
                    onClose()
                } else {
                    found = channel
                }
            } catch PicksFeedClient.Problem.noSuchChannel {
                problem = "No channel found under that. Check the spelling, or paste a link."
            } catch {
                problem = "Can’t reach YouTube right now."
            }
        }
    }
}
