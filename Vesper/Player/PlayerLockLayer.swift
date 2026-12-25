import SwiftUI

/// Covers a locked player: touches do nothing except show the button that
/// unlocks it, which leaves again by itself.
struct PlayerLockLayer: View {
    let metrics: PlayerMetrics
    let onUnlock: () -> Void

    @State private var showsButton = true
    @State private var touches = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showsButton = true }
                    touches += 1
                }
                .accessibilityHidden(true)
            if showsButton {
                Button(action: onUnlock) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 17, weight: .semibold))
                        Text("Locked · Tap here to unlock")
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .frame(height: 54)
                    .vesperGlass(in: Capsule(style: .continuous))
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Unlock the player")
                .padding(.bottom, metrics.bottom)
                .transition(.opacity)
            }
        }
        .task(id: touches) {
            guard !UIAccessibility.isVoiceOverRunning else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { showsButton = false }
        }
    }
}
