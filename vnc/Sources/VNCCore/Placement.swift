import Foundation

/// Where the front window goes, by the names Raycast gives the positions (lib/wrangle/window_words.rb has the words).
public struct Placement: Equatable, Sendable {
    public let name: String

    public init?(rawValue: String) {
        guard Placement.grid[rawValue] != nil || Placement.relative.contains(rawValue)
            || Placement.special.contains(rawValue) else { return nil }
        name = rawValue
    }

    /// Left, top, width and height in 24ths of the screen's usable area.
    static let grid: [String: (Int, Int, Int, Int)] = {
        var grid: [String: (Int, Int, Int, Int)] = [
            "full": (0, 0, 24, 24), "left-half": (0, 0, 12, 24), "right-half": (12, 0, 12, 24),
            "top-half": (0, 0, 24, 12), "bottom-half": (0, 12, 24, 12), "center-half": (6, 0, 12, 24),
            "top-left": (0, 0, 12, 12), "top-right": (12, 0, 12, 12), "bottom-left": (0, 12, 12, 12),
            "bottom-right": (12, 12, 12, 12), "first-third": (0, 0, 8, 24), "center-third": (8, 0, 8, 24),
            "last-third": (16, 0, 8, 24), "top-third": (0, 0, 24, 8), "middle-third": (0, 8, 24, 8),
            "bottom-third": (0, 16, 24, 8), "first-two-thirds": (0, 0, 16, 24), "center-two-thirds": (4, 0, 16, 24),
            "last-two-thirds": (8, 0, 16, 24), "top-two-thirds": (0, 0, 24, 16), "bottom-two-thirds": (0, 8, 24, 16),
            "top-center-two-thirds": (4, 0, 16, 12), "bottom-center-two-thirds": (4, 12, 16, 12),
            "first-three-fourths": (0, 0, 18, 24), "center-three-fourths": (3, 0, 18, 24),
            "last-three-fourths": (6, 0, 18, 24), "top-three-fourths": (0, 0, 24, 18),
            "bottom-three-fourths": (0, 6, 24, 18),
        ]
        for (number, fourth) in ["first", "second", "third", "last"].enumerated() {
            grid["\(fourth)-fourth"] = (number * 6, 0, 6, 24)
            grid["top-\(fourth)-fourth"] = (0, number * 6, 24, 6)
        }
        for (number, column) in ["left", "center", "right"].enumerated() {
            grid["top-\(column)-sixth"] = (number * 8, 0, 8, 12)
            grid["bottom-\(column)-sixth"] = (number * 8, 12, 8, 12)
        }
        return grid
    }()
    /// Depend on where the window is now.
    static let relative: Set<String> = ["center", "almost-full", "reasonable", "max-height", "max-width", "larger",
                                        "smaller", "move-left", "move-right", "move-top", "move-bottom",
                                        "next-display", "previous-display"]
    /// Not a frame: the Mac tool does these itself.
    public static let special: Set<String> = ["fullscreen", "exit-fullscreen", "minimize", "restore"]

    /// The frame moved, not resized, so that it is on the screen it shares most with (the first when it is on none).
    public static func inside(_ frame: CGRect, areas: [CGRect]) -> CGRect {
        var best = areas.first
        var most: CGFloat = 0
        for area in areas {
            let both = area.intersection(frame)
            if !both.isNull, both.width * both.height > most { (best, most) = (area, both.width * both.height) }
        }
        guard let area = best else { return frame }
        var moved = frame
        moved.origin.x = max(area.minX, min(frame.minX, area.maxX - frame.width))
        moved.origin.y = max(area.minY, min(frame.minY, area.maxY - frame.height))
        return moved
    }

    /// Whether a window is where it was sent, as far as its app allows: a terminal's size goes by whole letters.
    public static func near(_ one: CGRect, _ two: CGRect) -> Bool {
        abs(one.minX - two.minX) <= 40 && abs(one.minY - two.minY) <= 40
            && abs(one.width - two.width) <= 40 && abs(one.height - two.height) <= 40
    }

    /// The window's new frame, counted from the top left. `areas`: each screen's usable area.
    public func frame(for window: CGRect, areas: [CGRect]) -> CGRect? {
        let shared = { (area: CGRect) -> CGFloat in
            let both = area.intersection(window)
            return both.isNull ? 0 : both.width * both.height
        }
        guard let index = areas.indices.max(by: { shared(areas[$0]) < shared(areas[$1]) }) else { return nil }
        let area = areas[index]
        if let (x, y, width, height) = Placement.grid[name] {
            // Edges are rounded, not sizes, so neighbours meet.
            let across = { (part: Int) in (area.width * CGFloat(part) / 24).rounded(.down) }
            let down = { (part: Int) in (area.height * CGFloat(part) / 24).rounded(.down) }
            return CGRect(x: area.minX + across(x), y: area.minY + down(y),
                          width: across(x + width) - across(x), height: down(y + height) - down(y))
        }
        func centered(_ width: CGFloat, _ height: CGFloat, on point: CGPoint) -> CGRect {
            let size = CGSize(width: min(width, area.width).rounded(), height: min(height, area.height).rounded())
            return CGRect(x: max(area.minX, min(point.x - size.width / 2, area.maxX - size.width)).rounded(),
                          y: max(area.minY, min(point.y - size.height / 2, area.maxY - size.height)).rounded(),
                          width: size.width, height: size.height)
        }
        let middle = CGPoint(x: area.midX, y: area.midY)
        let here = CGPoint(x: window.midX, y: window.midY)
        var moved = window
        switch name {
        case "center": return centered(window.width, window.height, on: middle)
        case "almost-full": return centered(area.width * 0.9, area.height * 0.9, on: middle)
        case "reasonable": return centered(min(area.width * 0.6, 1025), min(area.height * 0.6, 900), on: middle)
        case "max-height": return CGRect(x: window.minX, y: area.minY, width: window.width, height: area.height)
        case "max-width": return CGRect(x: area.minX, y: window.minY, width: area.width, height: window.height)
        case "larger": return centered(window.width + area.width / 10, window.height + area.height / 10, on: here)
        case "smaller":
            return centered(max(window.width - area.width / 10, 200), max(window.height - area.height / 10, 150), on: here)
        case "move-left": moved.origin.x = area.minX
        case "move-right": moved.origin.x = max(area.minX, area.maxX - window.width)
        case "move-top": moved.origin.y = area.minY
        case "move-bottom": moved.origin.y = max(area.minY, area.maxY - window.height)
        case "next-display", "previous-display":
            guard areas.count > 1 else { return nil }
            let other = areas[(index + (name == "next-display" ? 1 : areas.count - 1)) % areas.count]
            // The same place and share of the screen on the other one.
            let width = min(window.width * other.width / area.width, other.width).rounded()
            let height = min(window.height * other.height / area.height, other.height).rounded()
            let scaled = CGRect(x: (other.minX + (window.minX - area.minX) * other.width / area.width).rounded(),
                                y: (other.minY + (window.minY - area.minY) * other.height / area.height).rounded(),
                                width: width, height: height)
            return Placement.inside(scaled, areas: [other])
        default: return nil
        }
        return moved
    }
}
