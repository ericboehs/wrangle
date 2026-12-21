// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
import Foundation

/// One of the host Mac's displays inside the combined framebuffer Screen Sharing sends
/// (docs/plans/mac-screen.md): plain RFB has one screen for all of them, so "one display" is a crop
/// of it. The host reads the rects from NSScreen in its own pixel space; screensharingd may send
/// points or pixels, so each rect is scaled by how the framebuffer compares with the displays'
/// bounding box rather than trusted as framebuffer coordinates.
public enum DisplayCrop {
    public struct Display: Sendable, Equatable {
        public var id: Int
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
        public var main: Bool

        public init(id: Int, x: Int, y: Int, width: Int, height: Int, main: Bool = false) {
            self.id = id
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.main = main
        }
    }

    /// `display`'s rect in a `width`×`height` framebuffer, scaled from the displays' bounding box
    /// and clipped to the framebuffer. nil when it has no area there (a display list that doesn't
    /// describe this framebuffer).
    public static func rect(for display: Display, among displays: [Display], width: Int, height: Int)
        -> Framebuffer.Rect?
    {
        let shown = displays.filter { $0.width > 0 && $0.height > 0 }
        guard width > 0, height > 0, !shown.isEmpty, display.width > 0, display.height > 0 else { return nil }
        let minX = shown.map(\.x).min() ?? 0
        let minY = shown.map(\.y).min() ?? 0
        let spanX = (shown.map { $0.x + $0.width }.max() ?? 0) - minX
        let spanY = (shown.map { $0.y + $0.height }.max() ?? 0) - minY
        guard spanX > 0, spanY > 0 else { return nil }
        let sx = Double(width) / Double(spanX)
        let sy = Double(height) / Double(spanY)
        let x0 = Int((Double(display.x - minX) * sx).rounded())
        let y0 = Int((Double(display.y - minY) * sy).rounded())
        let x1 = Int((Double(display.x - minX + display.width) * sx).rounded())
        let y1 = Int((Double(display.y - minY + display.height) * sy).rounded())
        return Framebuffer.Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).clipped(width: width, height: height)
    }

    /// `display`'s rect from the Mac's own layout (DisplayInfo2, framebuffer pixels already), found
    /// by its id or its size, or else from the host's rects (`rect(for:among:)`), which are scaled: screensharingd
    /// doesn't place displays of different heights where NSScreen's points say (Eric, build 1415).
    public static func rect(
        for display: Display, among displays: [Display], layout: [Display], width: Int, height: Int
    ) -> Framebuffer.Rect? {
        // By id; else by size, when exactly one has this display's (the record's id may not be
        // NSScreen's number).
        let sized = layout.filter { $0.width == display.width && $0.height == display.height }
        if let exact = layout.first(where: { $0.id == display.id }) ?? (sized.count == 1 ? sized.first : nil),
            let rect = Framebuffer.Rect(x: exact.x, y: exact.y, width: exact.width, height: exact.height)
                .clipped(width: width, height: height)
        {
            return rect
        }
        return rect(for: display, among: displays, width: width, height: height)
    }

    /// `rect` moved up or down to where its display's pixels are in `screen`. screensharingd leaves
    /// the room around displays of different heights black, but doesn't always place a display
    /// where NSScreen's points say: e14's 1080-point display sat 351 pixels down, not the 702 its
    /// points made (Eric, build 1417). Its columns' first and last lit rows bound it; a span taller
    /// than the display means another display shares the columns, and the rect is kept as it is.
    public static func settled(_ rect: Framebuffer.Rect, in screen: Framebuffer) -> Framebuffer.Rect {
        guard rect.width > 0, rect.height > 0, rect.height < screen.height else { return rect }
        let columns = (0..<9).map { rect.x + rect.width * (2 * $0 + 1) / 18 }
        func lit(_ y: Int) -> Bool { columns.contains { (screen.pixel(x: $0, y: y) ?? 0) & 0x00FF_FFFF != 0 } }
        guard let top = (0..<screen.height).first(where: lit),
            let bottom = (0..<screen.height).reversed().first(where: lit)
        else { return rect }
        guard bottom - top + 1 <= rect.height else { return rect }
        // A display dark at an edge leaves some play: keep the host's y if it fits, else the
        // nearest y that holds every lit row.
        let lowest = max(0, bottom - rect.height + 1)
        let highest = min(top, screen.height - rect.height)
        guard lowest <= highest else { return rect }
        var moved = rect
        moved.y = min(max(rect.y, lowest), highest)
        return moved
    }

    /// Apple's DisplayInfo2 (pseudo-encoding 1105), its two-byte length first. Version 5's layout,
    /// as rootshell-vnc reads it (MIT): the display count at byte 20, then 56-byte records from
    /// byte 22, each with its display id (big-endian UInt32) at +16 and its framebuffer bounds at
    /// +28 as big-endian UInt16 minY, minX, maxY, maxX. Anything that doesn't fit is dropped.
    public static func parseDisplayInfo2(_ payload: Data) -> [Display] {
        let bytes = [UInt8](payload)
        guard bytes.count >= 40 else { return [] }
        func u16(_ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
        func u32(_ at: Int) -> Int {
            Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
        }
        let count = u16(20)
        guard (1...16).contains(count) else { return [] }
        return (0..<count).compactMap { index in
            let record = 22 + index * 56
            let bounds = record + 28
            guard bounds + 8 <= bytes.count else { return nil }
            let minY = u16(bounds), minX = u16(bounds + 2), maxY = u16(bounds + 4), maxX = u16(bounds + 6)
            guard maxX > minX, maxY > minY else { return nil }
            return Display(id: u32(record + 16), x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }
}

extension Framebuffer {
    /// The part of the screen inside `area` (clipped to it) as a screen of its own: what the viewer
    /// draws when it shows one of the Mac's displays. Empty when the area misses the screen.
    public func cropped(to area: Rect) -> Framebuffer {
        guard let clip = area.clipped(width: width, height: height) else { return Framebuffer() }
        var out = Framebuffer(width: clip.width, height: clip.height)
        out.copyPixels(from: self, area: clip)
        return out
    }
}
