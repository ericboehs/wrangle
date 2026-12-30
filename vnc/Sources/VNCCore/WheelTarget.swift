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
