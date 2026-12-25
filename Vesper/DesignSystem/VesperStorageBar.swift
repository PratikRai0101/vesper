import SwiftUI

struct VesperStorageSegment: Identifiable, Hashable {
    let id: String
    let fraction: Double
    let color: Color

    init(id: String = UUID().uuidString, fraction: Double, color: Color) {
        self.id = id
        self.fraction = fraction
        self.color = color
    }
}

/// Segmented storage bar from the Space boards: 14 pt high, 7 pt radius,
/// white 16% free track, 2 pt gaps between segments.
struct VesperStorageBar: View {
    let segments: [VesperStorageSegment]
    var height: CGFloat = VesperLayout.storageBarHeight

    init(segments: [VesperStorageSegment], height: CGFloat = VesperLayout.storageBarHeight) {
        self.segments = segments
        self.height = height
    }

    init(
        downloadsFraction: Double,
        cacheFraction: Double,
        height: CGFloat = VesperLayout.storageBarHeight
    ) {
        self.init(
            segments: [
                VesperStorageSegment(id: "downloads", fraction: downloadsFraction, color: .white),
                VesperStorageSegment(id: "cache", fraction: cacheFraction, color: VesperTheme.accent)
            ],
            height: height
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let count = max(0, segments.count - 1)
            let available = max(0, proxy.size.width - CGFloat(count) * 2)
            HStack(spacing: 2) {
                ForEach(segments) { segment in
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(segment.color)
                        .frame(
                            width: available * min(1, max(0, segment.fraction))
                        )
                }
                Spacer(minLength: 0)
            }
            .frame(width: proxy.size.width, height: height, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                    .fill(Color.white.opacity(0.16))
            )
            .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Storage usage")
    }
}

/// Legend row beneath the storage bar: 10 pt colour dot, label and value.
struct VesperStorageLegendRow: View {
    let color: Color
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(spacing: 10) {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                Text(title)
                    .font(.system(size: 16))
                    .foregroundStyle(VesperTheme.textPrimary)
            }
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 16).monospacedDigit())
                .foregroundStyle(VesperTheme.textSecondary)
        }
    }
}

#Preview("Storage bar") {
    ZStack {
        VesperTheme.pageBackground.ignoresSafeArea()
        VStack(alignment: .leading, spacing: 16) {
            VesperStorageBar(downloadsFraction: 0.14, cacheFraction: 0.08)
            VesperStorageLegendRow(color: .white, title: "Downloads", value: "5.2 GB")
            VesperStorageLegendRow(color: VesperTheme.accent, title: "Stream cache", value: "2.1 GB")
            VesperStorageLegendRow(color: Color.white.opacity(0.3), title: "Free", value: "61 GB")
        }
        .padding(32)
    }
}
