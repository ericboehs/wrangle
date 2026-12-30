import Foundation

extension NamedFind {
    /// A control can draw its own label. Unread text is not an empty search result.
    public func absentInFront(textMatches: [VNCSaysMatch]?) -> Bool {
        textMatches?.isEmpty == true && decision == .none && note == nil && !refused
    }
}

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

    // A page may draw these labels without exposing them to accessibility.
    private static let pageActions: Set<String> = [
        "next", "back", "previous", "forward", "continue", "settings", "ok", "okay", "done", "share", "join", "start", "call",
        "cancel", "finish", "skip", "submit", "confirm", "yes", "no", "accept", "decline", "allow", "deny", "apply", "retry",
        "open", "search", "help", "home", "menu", "more", "sign in", "log in", "sign up", "play", "pause", "stop", "leave"
    ]

    public func browserControl(_ query: String, loaded: (Int) -> Bool) -> Int? {
        guard ready(query, browser: true, loaded: loaded), case .success(let index) = plain(query, rows: false) else { return nil }
        let node = nodes[index]
        let path = ancestors(of: index).map { nodes[$0].role }
        let tab = node.role == "AXTab" || node.subrole == "AXTabButton" || (node.role == "AXRadioButton" && path.contains("AXTabGroup"))
        guard node.shown == node.frame, node.names.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }),
              tab || (node.role == "AXButton" && path.contains("AXToolbar")),
              !tab || !Self.pageActions.contains(VNCSays.normalize(query)),
              LookOnce.harmless(texts(of: index), address: nil, refused: nil) else { return nil }
        return index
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
