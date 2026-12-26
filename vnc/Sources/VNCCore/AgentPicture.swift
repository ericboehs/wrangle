import Foundation

/// Bounds in global screen points. Finding a click needs every possible match; showing the result only needs the
/// window in front. A native menu is searched on its own, never together with the document behind it.
public enum AgentPicture {
    public static func search(display: CGRect, windows: [CGRect], menus: [CGRect], bar: CGFloat) -> CGRect {
        if !menus.isEmpty { return enclosing(menus, on: display) ?? display }
        guard let app = enclosing(windows, on: display) else { return display }
        return app.union(CGRect(x: display.minX, y: display.minY, width: display.width, height: bar)).intersection(display)
    }

    public static func result(display: CGRect, front: CGRect?, menus: [CGRect]) -> CGRect {
        guard let front, !front.intersection(display).isEmpty else { return display }
        return enclosing([front] + menus, on: display) ?? display
    }

    private static func enclosing(_ windows: [CGRect], on display: CGRect) -> CGRect? {
        let box = windows.reduce(CGRect.null) { $0.union($1.intersection(display)) }.integral.intersection(display)
        return box.isEmpty ? nil : box
    }
}
