import ApplicationServices
import VNCCore

extension ThisMac {
    @MainActor struct WheelPane {
        let element: AXUIElement
        let bar: AXUIElement?
        let target: WheelTarget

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
            return to == .bottom || to == .down ? up && !down : down && !up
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
        func pane(_ node: AXUIElement) -> WheelPane? {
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
            return WheelPane(element: node, bar: bar, target: target)
        }
        if let cursor, window.contains(cursor) {
            // A nearby label can identify the pane when the cursor hits a gap.
            let limit = ContinuousClock.now + .milliseconds(250)
            for offset in [0.0, -42, 42] {
                let sample = CGPoint(x: cursor.x, y: cursor.y + offset)
                guard window.contains(sample) else { continue }
                var current = hitElement(at: sample)
                var path: [WheelPane] = []
                for _ in 0..<200 {
                    guard ContinuousClock.now < limit, let node = current, role(node) != "AXWindow" else { break }
                    if let found = pane(node), found.target.box.contains(cursor) {
                        path.append(found)
                        if path.count == 1, !found.target.atEnd(to), !found.onlyOppositePage(to) { return found }
                    }
                    current = element(attribute(node, kAXParentAttribute))
                }
                if let index = WheelTarget.ancestor(path.map(\.target), to: to, stopped: { path[$0].onlyOppositePage(to) }) {
                    return path[index]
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
            if let found = pane(node) {
                panes.append(found)
            } else if ["AXWindow", "AXGroup", "AXSplitGroup", "AXTabGroup", "AXSheet", "AXWebArea"].contains(role(node)) {
                queue.append(contentsOf: children(node).prefix(80))
            }
        }
        let targets = panes.map(\.target)
        let best = WheelTarget.pick(targets, cursor: cursor, to: to) ?? panes.indices.max {
            targets[$0].box.width * targets[$0].box.height < targets[$1].box.width * targets[$1].box.height
        }
        return best.map { panes[$0] }
    }

    /// Only what is right there, or the control whose part it is. No answer in time is no control.
    static func controlTakesWheel(at point: CGPoint) -> Bool {
        guard let hit = hitElement(at: point) else { return false }
        if role(hit).map({ WheelTarget.takesWheel($0) }) == true { return true }
        guard let parent = element(attribute(hit, kAXParentAttribute)) else { return false }
        return role(parent).map { WheelTarget.takesWheel($0) } == true
    }

    /// Rejects embedded controls and points inside a different scrolling pane.
    static func wheelSafe(at point: CGPoint, in pane: WheelPane?, window: CGRect, until deadline: ContinuousClock.Instant) -> Bool {
        guard ContinuousClock.now < deadline else { return false }
        func blocks(_ node: AXUIElement) -> Bool {
            guard let kind = role(node) else { return true }
            if WheelTarget.takesWheel(kind) { return true }
            if ["AXGroup", "AXImage", "AXUnknown", "AXLayoutArea", "AXGenericElement"].contains(kind) {
                let detail = [kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXDescriptionAttribute]
                    .compactMap { attribute(node, $0) as? String }.joined(separator: " ")
                if WheelTarget.takesWheel(kind, detail: detail) { return true }
            }
            guard pane != nil else { return false }
            if kind == "AXScrollArea" { return true }
            // Individual cells inherit page actions. Apply the same pane size test as discovery.
            guard kind == "AXGroup", let bounds = frame(of: node), bounds.intersection(window).height >= window.height / 3 else { return false }
            var names: CFArray?
            guard AXUIElementCopyActionNames(node, &names) == .success, let actions = names as? [String] else { return false }
            return actions.contains("AXScrollDownByPage") || actions.contains("AXScrollUpByPage")
        }
        return WheelTarget.clearPath(from: hitElement(at: point), pane: pane.map { pane in { CFEqual(pane.element, $0) } },
                                     blocks: blocks, parent: { element(attribute($0, kAXParentAttribute)) },
                                     expired: { ContinuousClock.now > deadline })
    }
}
