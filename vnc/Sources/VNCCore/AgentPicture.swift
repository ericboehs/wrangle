import Foundation

/// Bounds in global screen points. Finding a click needs every possible match; showing the result only needs the
/// window in front. A native menu is searched on its own, never together with the document behind it.
public enum AgentPicture {
    public static func search(display: CGRect, windows: [CGRect], menus: [CGRect], bar: CGFloat) -> CGRect {
        if !menus.isEmpty { return enclosing(menus, on: display) ?? display }
        guard let app = enclosing(windows, on: display) else { return display }
        return app.union(CGRect(x: display.minX, y: display.minY, width: display.width, height: bar)).intersection(display)
    }

    /// The window the user works in, of an app's windows from front to back. The front one may be a strip of its own:
    /// Safari and Chrome show a link's address in a window over the page while the mouse is on the link.
    public static func front(of windows: [CGRect], focused: CGRect?) -> CGRect? {
        if let focused, let window = windows.first(where: { WindowFrames.same($0, focused) }) { return window }
        return windows.first { $0.width >= 200 && $0.height >= 100 } ?? windows.first
    }

    /// That window with whatever of the app's lies in front of it.
    public static func shown(_ windows: [CGRect], focused: CGRect?) -> CGRect? {
        guard let front = front(of: windows, focused: focused), let index = windows.firstIndex(of: front) else { return nil }
        return windows[...index].reduce(front) { $0.union($1) }
    }

    public static func result(display: CGRect, front: CGRect?, menus: [CGRect]) -> CGRect {
        guard let front, !front.intersection(display).isEmpty else { return display }
        return enclosing([front] + menus, on: display) ?? display
    }

    /// A second reading of a single click can reuse the first reading where every pixel is identical. Keep
    /// whole lines at both edges, and enough room around the change to see a new line there in full.
    public static func changedBand(_ first: Framebuffer, _ next: Framebuffer, lines: [OCRLine], margin: Int) -> Framebuffer.Rect? {
        guard first.width == next.width, first.height == next.height, first.width > 0 else { return nil }
        let width = first.width, height = first.height
        func differs(_ row: Int) -> Bool {
            let range = row * width..<(row + 1) * width
            return first.pixels[range] != next.pixels[range]
        }
        guard let top = (0..<height).first(where: differs), let bottom = (top..<height).last(where: differs) else { return nil }
        var y = max(0, top - margin), end = min(height, bottom + 1 + margin)
        for line in lines.sorted(by: { $0.y + $0.h > $1.y + $1.h }) where line.y < y && line.y + line.h > y { y = line.y }
        for line in lines.sorted(by: { $0.y < $1.y }) where line.y < end && line.y + line.h > end { end = line.y + line.h }
        guard end - y < height / 2, y >= 0, end <= height else { return nil }
        return .init(x: 0, y: y, width: width, height: end - y)
    }

    private static func enclosing(_ windows: [CGRect], on display: CGRect) -> CGRect? {
        let box = windows.reduce(CGRect.null) { $0.union($1.intersection(display)) }.integral.intersection(display)
        return box.isEmpty ? nil : box
    }
}
