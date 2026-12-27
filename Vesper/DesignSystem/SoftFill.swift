import CoreImage
import UIKit

/// The blurred copy behind a picture that does not have the shape of its card.
@MainActor
enum SoftFill {
    /// Blurring while drawing costs power on every scrolled frame, so each
    /// picture is blurred once, very small. Entries go away with their picture.
    private static let made = NSMapTable<UIImage, UIImage>.weakToStrongObjects()
    private static let context = CIContext()

    /// Only for a poster in a wide frame or a still in a tall one. Small
    /// differences are still cropped, which nobody notices.
    nonisolated static func isNeeded(picture: CGSize, frame: CGSize) -> Bool {
        guard picture.width > 0, picture.height > 0, frame.width > 0, frame.height > 0 else { return false }
        let picture = picture.width / picture.height, frame = frame.width / frame.height
        return (picture < 0.85 && frame > 1.2) || (picture > 1.2 && frame < 0.85)
    }

    static func picture(for image: UIImage) -> UIImage {
        if let known = made.object(forKey: image) { return known }
        let result = blurred(image) ?? image
        made.setObject(result, forKey: image)
        return result
    }

    private static func blurred(_ image: UIImage) -> UIImage? {
        let scale = 96 / max(image.size.width, image.size.height, 1)
        let size = CGSize(
            width: max(1, (image.size.width * scale).rounded()),
            height: max(1, (image.size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let input = CIImage(image: small) else { return nil }
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: 7).cropped(to: input.extent)
        return context.createCGImage(output, from: input.extent).map { UIImage(cgImage: $0) }
    }
}
