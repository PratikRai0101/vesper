import SwiftUI

/// Every single thing Picks remember, with a way to take each one back.
struct PicksKnowledgeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppRouter.self) private var router

    @State private var asksToErase = false

    private var picks: PicksModel { container.picks }

    var body: some View {
        VesperPage(onBack: { router.goBack() }, topInset: 104) { layout, _ in
            VStack(alignment: .leading, spacing: 0) {
                Text("What Vesper knows")
                    .font(VesperFont.pageTitle)
                    .tracking(-1.3)
                    .accessibilityAddTraits(.isHeader)
                Text("This list is all of it, and it stays on this iPad.")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .padding(.top, 12)
                    .padding(.bottom, 30)
                if layout == .landscape {
                    HStack(alignment: .top, spacing: 92) {
                        list.frame(maxWidth: 620, alignment: .leading).layoutPriority(1)
                        VStack(alignment: .leading, spacing: 48) { workedOut; youTube }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 44) {
                        list
                        workedOut
                        youTube
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, layout.horizontalMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .vesperConfirmationDialog(
            isPresented: $asksToErase,
            title: "Erase everything?",
            message: "Vesper forgets what you finished, stopped and skipped, and which picks it already showed. The Watched list goes too. Your saved and loved videos and your channels stay.",
            destructiveTitle: "Erase",
            safeTitle: "Keep it",
            onDestructive: { picks.change { $0.eraseLearned() } }
        )
    }

    // MARK: - The list

    @ViewBuilder
    private var list: some View {
        let events = picks.state.events
        VStack(alignment: .leading, spacing: 0) {
            if events.isEmpty {
                Text("Nothing yet. What you finish, save, love and skip in Picks shows up here.")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.white.opacity(0.86))
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { divider }
            }
            LazyVStack(spacing: 0) {
                ForEach(events) { row($0) }
            }
            if !picks.state.shownIDs.isEmpty {
                Text("It also remembers which picks it already showed you, so they don’t come back.")
                    .font(VesperFont.listSub)
                    .lineSpacing(4)
                    .foregroundStyle(Color.white.opacity(0.7))
                    .padding(.top, events.isEmpty ? 0 : 20)
            }
            if !events.isEmpty || !picks.state.shownIDs.isEmpty {
                PicksQuietPill(title: "Erase everything") { asksToErase = true }
                    .padding(.top, 26)
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(VesperTheme.divider).frame(height: 1)
    }

    private func row(_ event: PickEvent) -> some View {
        HStack(spacing: 16) {
            Text(event.kind.name)
                .foregroundStyle(Color.white.opacity(0.7))
                .frame(width: 92, alignment: .leading)
            Text(event.video.title)
                .fontWeight(.semibold)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(PicksWords.day(event.date, now: Date()))
                .foregroundStyle(Color.white.opacity(0.7))
            Button {
                withAnimation(.easeOut(duration: 0.2)) { picks.change { $0.forget(event) } }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -12)
            .accessibilityLabel("Forget \(event.video.title)")
        }
        .font(VesperFont.footnote)
        .frame(minHeight: 60)
        .overlay(alignment: .top) { divider }
    }

    // MARK: - Beside it

    private var workedOut: some View {
        let lines = PicksWords.workedOut(picks.state)
        return VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "What it has worked out")
            if lines.isEmpty {
                Text("Nothing yet. It needs a few videos first.")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.white.opacity(0.92))
            }
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.system(size: 17))
                    .lineSpacing(4)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var youTube: some View {
        VStack(alignment: .leading, spacing: 14) {
            VesperSectionHeading(title: "What YouTube can see")
            Text("The videos you play here, because they run in YouTube’s own player, and that this iPad looks up these channels. Never who you are, and not your skips, saves, loves or settings. Only “Open in YouTube” takes a video to your own account.")
                .font(.system(size: 17))
                .lineSpacing(5)
                .foregroundStyle(Color.white.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
