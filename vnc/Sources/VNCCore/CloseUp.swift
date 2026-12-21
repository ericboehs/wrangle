import Foundation

/// A close-up screenshot: a ref's box (with padding) or a region, cropped from the framebuffer and
/// enlarged so small text (a CAPTCHA, fine print) is legible without zooming the page itself.
public enum CloseUp {
    /// Padding around a ref's box, in framebuffer pixels.
    public static let defaultPadding = 16
    /// A close-up is enlarged until its longer side reaches this many pixels...
    public static let targetLongSide = 1400
    /// ...but never by more than this factor (beyond it the pixels just get blockier).
    public static let maxScale = 4.0

    /// The area to crop for a ref: its box grown by `padding` on every side, clipped to the screen.
    /// Nil when the box lies entirely off the framebuffer.
    public static func rect(
        for box: ObservedBox, padding: Int = defaultPadding, width: Int, height: Int
    ) -> Framebuffer.Rect? {
        let x0 = max(0, box.x - padding)
        let y0 = max(0, box.y - padding)
        let x1 = min(width, box.x + box.w + padding)
        let y1 = min(height, box.y + box.h + padding)
        guard x1 > x0, y1 > y0 else { return nil }
        return Framebuffer.Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// How much to enlarge a crop of `width` x `height`: an explicit scale (clamped to 1...maxScale)
    /// wins; otherwise enough to bring the longer side to `targetLongSide`, at least 1 and at most
    /// `maxScale`. A crop already that large is not shrunk.
    public static func scale(width: Int, height: Int, requested: Double? = nil) -> Double {
        if let requested { return min(max(requested, 1), maxScale) }
        let longSide = max(width, height)
        guard longSide > 0 else { return 1 }
        return min(max(Double(targetLongSide) / Double(longSide), 1), maxScale)
    }

    /// The enlarged pixel width for a crop at `scale`.
    public static func scaledWidth(_ width: Int, scale: Double) -> Int {
        max(1, Int((Double(width) * scale).rounded()))
    }
}
