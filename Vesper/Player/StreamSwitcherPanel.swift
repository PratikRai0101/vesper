import SwiftUI

/// Every Stream of the film or Episode; choosing one carries on at the same
/// moment.
struct StreamSwitcherPanel: View {
    let controller: PlayerController
    let onSwitched: () -> Void

    @State private var switchingID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("The video carries on where you are.")
                .font(.system(size: 15))
                .foregroundStyle(VesperTheme.textSecondary)
                .padding(.bottom, 12)
            ForEach(controller.availableStreams, id: \.stream.id) { ranked in
                row(ranked)
            }
        }
    }

    private func row(_ ranked: RankedStream) -> some View {
        let stream = ranked.stream
        let isPlaying = controller.currentStream.stream.id == stream.id
        let isBlocked = !ranked.isAllowed && !ranked.isLocalDownload
        return PlayerChoiceRow(
            title: Self.title(ranked),
            detail: Self.detail(ranked, isPlaying: isPlaying),
            trailing: StreamRowText.sizeLabel(stream.sizeBytes),
            isSelected: isPlaying,
            isBusy: switchingID == stream.id,
            isEnabled: !isBlocked && !ranked.opensWebPage
        ) {
            guard !isPlaying, switchingID == nil else { return }
            switchingID = stream.id
            onSwitched()
            Task {
                await controller.switchStream(to: ranked)
                switchingID = nil
            }
        }
    }

    static func title(_ ranked: RankedStream) -> String {
        let way = StreamRowText.wayLabel(for: ranked)
        return "\(StreamRowText.topQualityLabel(ranked.stream)) · \(way)"
    }

    static func detail(_ ranked: RankedStream, isPlaying: Bool) -> String {
        if isPlaying { return "Playing now" }
        if ranked.opensWebPage { return "Opens a web page, won’t play" }
        if !ranked.isLocalDownload, let reason = ranked.guardDecision.blockReason {
            return StreamRowText.blockedLabel(reason)
        }
        return StreamRowText.codecAndSoundLabel(for: ranked.stream)
    }
}
