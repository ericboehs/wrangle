import Foundation

extension NamedTree {
    private func ready(_ query: String, browser: Bool, loaded: (Int) -> Bool) -> Bool {
        guard complete, !deferred, !hollow, !awaitsPage, !nodes.isEmpty,
              LookOnce.harmless([query], address: nil, refused: nil), !FocusGuard.isGeneric([query]) else { return false }
        var page = false
        for (index, node) in nodes.enumerated() {
            if node.modal || FocusGuard.dialogSubroles.contains(node.subrole) || ["AXMenu", "AXSheet", "AXPopover"].contains(node.role) { return false }
            if node.role == "AXWebArea", node.shown != nil {
                guard loaded(index) else { return false }
                page = true
            }
        }
        return !browser || page
    }

    public func browserControl(_ query: String, loaded: (Int) -> Bool) -> Int? {
        guard ready(query, browser: true, loaded: loaded), case .success(let index) = plain(query, rows: false) else { return nil }
        let node = nodes[index]
        let path = ancestors(of: index).map { nodes[$0].role }
        guard node.shown == node.frame, node.names.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }),
              node.role == "AXTab" || node.subrole == "AXTabButton" || (node.role == "AXRadioButton" && path.contains("AXTabGroup"))
                || (node.role == "AXButton" && path.contains("AXToolbar")),
              LookOnce.harmless(texts(of: index), address: nil, refused: nil) else { return nil }
        return index
    }

    public func clearMiss(_ query: String, browser: Bool, loaded: (Int) -> Bool) -> Bool {
        guard ready(query, browser: browser, loaded: loaded), !skippedRows else { return false }
        return !nodes.contains { Self.match(query, anyOf: $0.names + [$0.value, $0.help]) != nil }
    }

    /// Only consider cell values in a selectable native row. Never turn arbitrary values into names.
    public func cellSelection(_ query: String) -> PressTarget? {
        guard ready(query, browser: false, loaded: { _ in false }) else { return nil }
        var cells = Set<Int>()
        for (i, node) in nodes.enumerated() where node.shown != nil {
            let words = node.names + (node.role == "AXCell" || node.role == "AXStaticText" ? [node.value] : [])
            guard words.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) else { continue }
            guard node.role == "AXCell" || node.role == "AXStaticText", node.shown == node.frame,
                  let cell = ([i] + ancestors(of: i)).first(where: { nodes[$0].role == "AXCell" }) else { return nil }
            cells.insert(cell)
        }
        guard cells.count == 1, let cell = cells.first, let row = nodes[cell].parent, nodes[row].role == "AXRow",
              let table = nodes[row].parent, ["AXTable", "AXOutline", "AXList"].contains(nodes[table].role),
              ancestors(of: row).last == 0, nodes[row].shown != nil, nodes[cell].shown != nil, nodes[table].enabled,
              within(row).allSatisfy({ nodes[$0].enabled && !nodes[$0].presses && ["AXRow", "AXCell", "AXStaticText", "AXGroup"].contains(nodes[$0].role) }),
              LookOnce.harmless(within(row).flatMap { nodes[$0].names + [nodes[$0].value, nodes[$0].help] }, address: nil, refused: nil)
        else { return nil }
        return .select(row: row, table: table)
    }
}

extension PressRules {
    public static func sameStrip(_ query: String, _ first: Framebuffer, _ next: Framebuffer, _ box: Framebuffer.Rect) -> Bool {
        first.width == next.width && first.height == next.height && box.inside(width: first.width, height: first.height)
            && LookOnce.harmless([query], address: nil, refused: nil)
            && first.cropped(to: box).pixels == next.cropped(to: box).pixels
    }
}
