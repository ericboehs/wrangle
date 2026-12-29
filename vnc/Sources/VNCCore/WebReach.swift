import CoreGraphics
import Foundation

extension NamedTarget {
    /// AX may report the destination before the picture moves. Require both to have
    /// moved and then stood still before ending the usual wait early.
    public func settled(from old: Framebuffer, previous: (CGRect?, Framebuffer), current: (CGRect?, Framebuffer)) -> Bool {
        guard let frame = current.0, frame.minY != box.minY, frame.size == box.size, previous.0 == frame else { return false }
        return ClickEffect.alike(previous.1, current.1) && !ClickEffect.alike(old, current.1)
    }

    /// The checked crop must still read the words. The whole picture rules out a second place.
    public func accountsForScroll(_ places: [CGPoint]) -> Bool {
        !wordless && places.count <= 1 && places.allSatisfy(box.contains)
    }

    /// Scrolling may move the control but may not change what it says or what kind it is.
    public func follows(_ before: NamedTarget) -> Bool {
        role == before.role && said == before.said && box.size == before.box.size && box.minY != before.box.minY
    }
}

extension NamedTree {
    public var readEntireDocument: Bool { complete && !deferred && !skippedRows && !hollow }

    /// On a miss, spend the unused part of the visible walk on the full
    /// document. Keep the same two-walk ceiling even on a very long page.
    public func remainingSearchBudget(_ budget: TimeInterval, spent: TimeInterval) -> TimeInterval {
        deferred ? budget + max(0, budget - spent) : budget
    }

    /// Is it worth completing the document search now? Check visible names in *all*
    /// the windows first. Only beyond() on the full document can justify skipping a wait.
    public func mayReach(_ query: String) -> Bool {
        guard complete, !hollow, !awaitsPage else { return false }
        var candidate = false
        for (i, node) in nodes.enumerated() where Self.match(query, anyOf: node.names + [node.value, node.help]) != nil {
            if node.shown != nil { return false }
            if ancestors(of: i).contains(where: { nodes[$0].role == "AXWebArea" }) { candidate = true }
        }
        return candidate
    }

    /// A hypothetical view of the entire document, for deciding whether to scroll, never where to click.
    public func beyond(_ query: String, loaded: (Int) -> Bool, collapsed: (Int) -> Bool) -> NamedTarget? {
        guard readEntireDocument, !awaitsPage else { return nil }
        var page = self
        for (i, node) in nodes.enumerated() {
            guard !node.hidden, node.role != "AXMenu", node.role != "AXSheet", !node.subrole.contains("Dialog") else { return nil }
            if node.shown != nil {
                if Self.match(query, anyOf: node.names + [node.value, node.help]) != nil { return nil }
            } else if node.frame.width >= 2, node.frame.height >= 2 {
                page.nodes[i].shown = node.frame
            }
        }
        // Plain text is no reason to move the page.
        guard case .success(let target) = page.certain(query, loaded: loaded), !target.requiresLabel, !target.requiresWhole else { return nil }
        let path = ancestors(of: target.control)
        guard let web = path.first(where: { nodes[$0].role == "AXWebArea" }), nodes[web].shown != nil,
            let scroll = path.first(where: { nodes[$0].role == "AXScrollArea" }), let viewport = nodes[scroll].shown,
            path.allSatisfy({ nodes[$0].enabled && !collapsed($0) && !nodes[$0].role.hasPrefix("AXMenu") }),
            nodes[target.control].shown == nil, !viewport.intersects(target.box),
            viewport.minX <= target.box.minX, viewport.maxX >= target.box.maxX,
            target.box.height <= viewport.height
        else { return nil }
        return target
    }
}
