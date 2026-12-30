import ApplicationServices
import VNCCore

extension ThisMac {
    @MainActor struct WheelPane {
        let element: AXUIElement
        let bar: AXUIElement?
        let target: WheelTarget
        let point: CGPoint

        var position: Double? {
            guard let bar, let value = attribute(bar, kAXValueAttribute) as? Double, (0...1).contains(value) else { return nil }
            return value
        }

        /// In some virtual lists the only end signal is the disappearance of one page action.
        func onlyOppositePage(_ to: WheelMove) -> Bool {
            guard bar == nil, target.content == nil, role(element) == "AXGroup" else { return false }
            var names: CFArray?
            guard AXUIElementCopyActionNames(element, &names) == .success, let actions = names as? [String] else { return false }
            let up = actions.contains("AXScrollUpByPage"), down = actions.contains("AXScrollDownByPage")
            return to == .bottom ? up && !down : down && !up
        }

        func refreshed() -> WheelTarget {
            WheelTarget(box: target.box, value: position, content: target.content == nil ? nil : frame(of: element))
        }

        /// A virtualized list has neither a bar nor one tall content view. The same first
        /// visible cell in the same position after a turn is evidence that scrolling stopped.
        func anchor() -> (AXUIElement, CGRect)? {
            guard bar == nil, target.content == nil else { return nil }
            for child in children(element).prefix(32) {
                if let box = frame(of: child), box.intersects(target.box) { return (child, box) }
            }
            return nil
        }
    }

    /// Use the actual hit path, not just a frame enclosing the cursor. A full-width
    /// transcript can be behind a narrow floating list. Some native views advertise
    /// page actions on a group instead of exposing AXScrollArea or an AXScrollBar.
    static func wheelPane(window: CGRect, cursor: CGPoint?, to: WheelMove) -> WheelPane? {
        func pane(_ node: AXUIElement, point: CGPoint?) -> WheelPane? {
            guard let kind = role(node), kind == "AXScrollArea" || kind == "AXGroup",
                  let bounds = frame(of: node) else { return nil }
            let box = bounds.intersection(window)
            guard box.width >= 20, box.height >= 64 else { return nil }
            let bar: AXUIElement?
            if kind == "AXScrollArea" {
                bar = element(attribute(node, kAXVerticalScrollBarAttribute))
            } else {
                var names: CFArray?
                guard box.height >= window.height / 3, AXUIElementCopyActionNames(node, &names) == .success,
                      let actions = names as? [String], actions.contains("AXScrollDownByPage") || actions.contains("AXScrollUpByPage")
                else { return nil }
                bar = nil
            }
            let value = bar.flatMap { attribute($0, kAXValueAttribute) as? Double }
            let target = WheelTarget(box: box, value: value, content: bounds.height > window.height ? bounds : nil)
            return WheelPane(element: node, bar: bar, target: target, point: point ?? CGPoint(x: box.midX, y: box.midY))
        }
        if let cursor, window.contains(cursor) {
            // Between paragraphs the hit can be the window itself. A nearby label can
            // identify the pane, but the wheel must still land at the original point.
            for offset in [0.0, -42, 42] {
                let sample = CGPoint(x: cursor.x, y: cursor.y + offset)
                guard window.contains(sample) else { continue }
                var current = hitElement(at: sample)
                for _ in 0..<20 {
                    guard let node = current, role(node) != "AXWindow" else { break }
                    if let found = pane(node, point: cursor), found.target.box.contains(cursor) { return found }
                    current = element(attribute(node, kAXParentAttribute))
                }
            }
        }
        guard let root = element(attribute(AXUIElementCreateApplication(expected), kAXFocusedWindowAttribute)) else { return nil }
        let deadline = ContinuousClock.now + .milliseconds(180)
        var queue = [root], panes: [WheelPane] = []
        var index = 0
        while index < queue.count, index < 160, ContinuousClock.now < deadline {
            let node = queue[index]
            index += 1
            if let found = pane(node, point: nil) {
                panes.append(found)
            } else if ["AXWindow", "AXGroup", "AXSplitGroup", "AXTabGroup", "AXSheet", "AXWebArea"].contains(role(node)) {
                queue.append(contentsOf: children(node).prefix(80))
            }
        }
        let targets = panes.map(\.target)
        let best = WheelTarget.pick(targets, cursor: cursor, to: to) ?? panes.indices.max {
            targets[$0].box.width * targets[$0].box.height < targets[$1].box.width * targets[$1].box.height
        }
        guard let best else { return nil }
        let found = panes[best]
        if let cursor, found.target.box.contains(cursor) {
            return WheelPane(element: found.element, bar: found.bar, target: found.target, point: cursor)
        }
        return found
    }
}
