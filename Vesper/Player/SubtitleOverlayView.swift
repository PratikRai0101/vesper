import SwiftUI
import UIKit

/// Draws the active subtitle: styled text for external and embedded text
/// tracks, or decoded bitmaps (PGS, VobSub, DVB) mapped into the video area.
struct SubtitleOverlayView: View {
    let controller: PlayerController
    let size: CGSize
    let showsControls: Bool
    /// Room the title and the bar take at the bottom while they are visible.
    var controlsInset: CGFloat = 168
    /// Width covered by an open panel, so subtitles stay beside it.
    var trailingInset: CGFloat = 0

    var body: some View {
        ZStack {
            if !controller.embeddedSubtitleDisplay.images.isEmpty {
                imageLayer(controller.embeddedSubtitleDisplay.images)
            } else if !controller.embeddedSubtitleDisplay.text.isEmpty {
                textBubble(controller.embeddedSubtitleDisplay.text)
            } else if !controller.activeSubtitleText.isEmpty {
                textBubble(controller.activeSubtitleText)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func textBubble(_ text: String) -> some View {
        let style = controller.subtitleStyle
        let bottomInset = showsControls
            ? max(style.bottomMargin, controlsInset)
            : style.bottomMargin
        return VStack {
            Spacer(minLength: 0)
            Text(text)
                .font(
                    .system(
                        size: style.fontSize,
                        weight: style.isBold ? .bold : .regular
                    )
                )
                .foregroundStyle(Color(hex: style.textColorHex))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(style.backgroundOpacity))
                )
                .padding(.horizontal, 48)
                .padding(.bottom, bottomInset)
        }
        .padding(.trailing, trailingInset)
        .animation(.easeInOut(duration: 0.15), value: showsControls)
    }

    private func imageLayer(_ images: [EmbeddedSubtitleImage]) -> some View {
        GeometryReader { geo in
            let lift = showsControls ? controlsInset : 0
            ZStack(alignment: .topLeading) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, item in
                    let rect = imageRect(for: item, in: geo.size)
                    Image(uiImage: item.image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(0, rect.width), height: max(0, rect.height))
                        .offset(x: rect.minX, y: rect.minY - lift)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
    }

    private func imageRect(for item: EmbeddedSubtitleImage, in available: CGSize) -> CGRect {
        let imageSize = item.image.size
        guard imageSize.width > 0, imageSize.height > 0,
              available.width > 0, available.height > 0 else {
            return .zero
        }
        let reference = item.referenceSize
        guard reference.width > 0, reference.height > 0 else {
            return fallbackImageRect(imageSize: imageSize, in: available)
        }
        let scale: CGFloat
        switch controller.aspectMode {
        case .fit:
            scale = min(available.width / reference.width, available.height / reference.height)
        case .fill:
            scale = max(available.width / reference.width, available.height / reference.height)
        }
        let videoOrigin = CGPoint(
            x: (available.width - reference.width * scale) / 2,
            y: (available.height - reference.height * scale) / 2
        )
        return CGRect(
            x: videoOrigin.x + item.origin.x * scale,
            y: videoOrigin.y + item.origin.y * scale,
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )
    }

    private func fallbackImageRect(imageSize: CGSize, in available: CGSize) -> CGRect {
        let maxWidth = available.width * 0.86
        let maxHeight = available.height * 0.35
        let scale = min(maxWidth / imageSize.width, maxHeight / imageSize.height, 1)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        let inset = controller.subtitleStyle.bottomMargin + (showsControls ? controlsInset : 0)
        return CGRect(
            x: (available.width - width) / 2,
            y: max(0, available.height - height - inset),
            width: width,
            height: height
        )
    }
}
