import CoreGraphics
import Foundation
import UIKit

/// Stills of older YouTube videos often have black bars baked in. On a page
/// without borders they look like a fault, so they are cut off.
enum BlackBars {
    static func applies(to url: URL?) -> Bool {
        url?.host?.lowercased() == "i.ytimg.com"
    }

    /// Every video has the small still, not every one the large ones.
    static func smallerStill(for url: URL) -> URL? {
        guard applies(to: url), url.lastPathComponent != "mqdefault.jpg" else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent("mqdefault.jpg")
    }

    static func trimmed(_ image: UIImage) -> UIImage {
        guard let picture = image.cgImage, let rect = content(of: picture),
              let cut = picture.cropping(to: rect) else { return image }
        return UIImage(cgImage: cut, scale: image.scale, orientation: image.imageOrientation)
    }

    /// The part of the picture inside the bars, or `nil` without any. Bars come
    /// in pairs of about the same size; a dark sky does not.
    static func content(of picture: CGImage) -> CGRect? {
        let columns = 160, rows = 90
        var pixels = [UInt8](repeating: 0, count: columns * rows)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(picture, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            return true
        }
        guard isDrawn else { return nil }

        func isBlackRow(_ row: Int) -> Bool { (0..<columns).allSatisfy { pixels[row * columns + $0] < 14 } }
        func isBlackColumn(_ column: Int) -> Bool { (0..<rows).allSatisfy { pixels[$0 * columns + column] < 14 } }

        let top = (0..<rows / 3).prefix(while: isBlackRow).count
        let bottom = (0..<rows / 3).prefix { isBlackRow(rows - 1 - $0) }.count
        let left = (0..<columns / 3).prefix(while: isBlackColumn).count
        let right = (0..<columns / 3).prefix { isBlackColumn(columns - 1 - $0) }.count

        // One more line than was black: the edge itself is a blend.
        let vertical = min(top, bottom) >= 3 && abs(top - bottom) <= 3 ? max(top, bottom) + 1 : 0
        let horizontal = min(left, right) >= 4 && abs(left - right) <= 4 ? max(left, right) + 1 : 0
        guard vertical > 0 || horizontal > 0, vertical < rows / 3, horizontal < columns / 3 else { return nil }

        let height = CGFloat(picture.height) / CGFloat(rows), width = CGFloat(picture.width) / CGFloat(columns)
        return CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
            .insetBy(dx: (CGFloat(horizontal) * width).rounded(), dy: (CGFloat(vertical) * height).rounded())
    }
}
