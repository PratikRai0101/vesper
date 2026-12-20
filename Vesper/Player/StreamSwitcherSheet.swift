import SwiftUI

/// Lists every ranked Stream for the current Title/Episode with quality, HDR,
/// codec, seeder, and size badges for one-tap mid-playback switching.
struct StreamSwitcherSheet: View {
    let controller: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var switchingStreamID: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(controller.availableStreams, id: \.stream.id) { ranked in
                        streamRow(ranked)
                    }
                }
                .padding(20)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Change Stream")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func streamRow(_ ranked: RankedStream) -> some View {
        let stream = ranked.stream
        let isActive = controller.currentStream.stream.id == stream.id
        let isBlocked = !ranked.isAllowed && !ranked.isLocalDownload
        let isSwitching = switchingStreamID == stream.id
        return Button {
            guard !isActive, !isBlocked else { return }
            switchingStreamID = stream.id
            Task {
                await controller.switchStream(to: ranked)
                switchingStreamID = nil
                dismiss()
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isActive ? .white : .white.opacity(0.4))
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 8) {
                    Text(streamTitle(stream))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 6) {
                        if isActive {
                            badge("Now Playing", systemImage: "play.fill", tint: .green)
                        }
                        if ranked.isLocalDownload {
                            badge("Download", systemImage: "arrow.down.circle.fill", tint: .mint)
                        }
                        if stream.isTorrent {
                            badge("P2P", systemImage: "dot.radiowaves.left.and.right", tint: .orange)
                        }
                        if let quality = stream.quality, !quality.isEmpty {
                            badge(quality, systemImage: nil, tint: .white)
                        }
                        if let hdr = stream.hdrFormat, !hdr.isEmpty {
                            badge(hdr, systemImage: nil, tint: .yellow)
                        }
                        if let codec = stream.codec, !codec.isEmpty {
                            badge(codec, systemImage: nil, tint: .white)
                        }
                        if let audio = stream.audioFormat, !audio.isEmpty {
                            badge(audio, systemImage: "waveform", tint: .white)
                        }
                    }

                    HStack(spacing: 12) {
                        if let seeders = stream.seeders {
                            Label("\(seeders) seeds", systemImage: "person.2.fill")
                                .foregroundStyle(seeders > 0 ? .green : .red)
                        }
                        if let size = stream.sizeBytes, size > 0 {
                            Label(byteText(size), systemImage: "internaldrive")
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        if isBlocked {
                            Label("Blocked by P2P guard", systemImage: "lock.fill")
                                .foregroundStyle(.orange)
                        }
                        if ranked.opensWebPage {
                            Label("Web page, won't play", systemImage: "globe")
                                .foregroundStyle(.orange)
                        }
                        if isSwitching {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        }
                    }
                    .font(.caption)
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isActive ? Color.white.opacity(0.16) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isActive ? Color.white.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .opacity(isBlocked ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isActive || isBlocked || switchingStreamID != nil)
    }

    private func streamTitle(_ stream: Stream) -> String {
        if let title = stream.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        switch stream.source {
        case .direct(let url):
            return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
        case .torrent(_, _, _, let fileName):
            return fileName ?? stream.id
        }
    }

    private func badge(_ text: String, systemImage: String?, tint: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(tint.opacity(0.14), in: Capsule())
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
