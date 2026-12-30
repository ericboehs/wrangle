import CoreGraphics

/// A native pane may expose a normalized scrollbar or a moving content frame, or neither.
public struct WheelTarget: Sendable {
    public let box: CGRect
    public let value: Double?
    public let content: CGRect?

    public init(box: CGRect, value: Double? = nil, content: CGRect? = nil) {
        self.box = box
        self.value = value
        self.content = content
    }

    public func atEnd(_ to: WheelMove) -> Bool {
        let up = to == .up || to == .top
        if let value { return value == (up ? 0 : 1) }
        guard let content, content.height > box.height else { return false }
        return up ? content.minY >= box.minY : content.maxY <= box.maxY
    }

    /// Only a hit path establishes ancestry. Overlapping rectangles can be siblings.
    public static func ancestor(_ path: [Self], to: WheelMove, stopped: (Int) -> Bool = { _ in false }) -> Int? {
        path.indices.first { !path[$0].atEnd(to) && !stopped($0) } ?? path.indices.first
    }

    public static func takesWheel(_ role: String, detail: String = "") -> Bool {
        switch role {
        case "AXSlider", "AXStepper", "AXIncrementor", "AXSpinButton", "AXComboBox", "AXPopUpButton",
             "AXDateField", "AXTimeField", "AXTextField", "AXNumberField", "AXScrollBar", "AXMenuButton": return true
        default:
            let label = (role + " " + detail).lowercased()
            return label.contains("axmap") || label.contains(/\bmaps?\b/) ||
                ["picker", "video", "canvas", "game", "player", "spin button"].contains { label.contains($0) }
        }
    }

    /// Whether nothing between a point and its pane takes the wheel for itself. What is above the pane doesn't matter,
    /// however deep the page is. Without a pane the whole path counts, and an app that tells nothing is scrolled as it is.
    public static func clearPath<Node>(from hit: Node?, pane: ((Node) -> Bool)?, blocks: (Node) -> Bool,
                                       parent: (Node) -> Node?, expired: () -> Bool) -> Bool {
        var current = hit
        for _ in 0..<200 {
            guard !expired() else { return false }
            guard let node = current else { return pane == nil }
            if let pane, pane(node) { return true }
            if blocks(node) { return false }
            current = parent(node)
        }
        return false
    }

    /// Samples suggest a pane, never permission to send there. Even the cursor must pass the hit test.
    public static func safePoint(in box: CGRect, cursor: CGPoint?, accepts: (CGPoint) -> Bool) -> CGPoint? {
        if let cursor, box.contains(cursor) {
            for offset in [0.0, -42, 42] {
                let sample = CGPoint(x: cursor.x, y: cursor.y + offset)
                if box.contains(sample), accepts(sample) { return sample }
            }
        }
        // Stagger the heights so a regular grid doesn't repeatedly land between lines of text.
        for y in [0.5, 0.31, 0.73, 0.14, 0.86, 0.57, 0.42] {
            for x in [0.5, 0.12, 0.8, 0.25, 0.94] {
                let point = CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height)
                if accepts(point) { return point }
            }
        }
        return nil
    }

    public static func pick(_ panes: [Self], cursor: CGPoint?, to: WheelMove) -> Int? {
        func smaller(_ a: Int, _ b: Int) -> Bool {
            panes[a].box.width * panes[a].box.height < panes[b].box.width * panes[b].box.height
        }
        // An explicit target stays selected even at its end. Don't redirect a second
        // request for the bottom to an unrelated pane behind it.
        if let cursor, let hit = panes.indices.filter({ panes[$0].box.contains(cursor) }).min(by: smaller) { return hit }
        return panes.indices.filter { !panes[$0].atEnd(to) }.max(by: smaller)
    }
}
