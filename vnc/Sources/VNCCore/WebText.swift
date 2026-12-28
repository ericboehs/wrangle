import CoreGraphics

extension NamedTree {
    public static func portrait(_ query: String) -> Bool {
        ["my avatar", "my profile picture"].contains(VNCSays.normalize(query))
    }

    /// Only a picture can identify this. Leave even offscreen names for the ordinary search.
    public func needsPortrait(_ query: String, loaded: (Int) -> Bool) -> Bool {
        guard Self.portrait(query), complete, !hollow, !skippedRows, !awaitsPage,
            nodes.contains(where: { $0.role == "AXWebArea" && $0.shown != nil }) else { return false }
        return nodes.indices.allSatisfy { index in
            let node = nodes[index]
            return !Self.names(query, node) && node.role != "AXMenu" && node.role != "AXSheet"
                && !node.subrole.contains("Dialog") && (node.role != "AXWebArea" || loaded(index))
        }
    }

    /// OCR can miss one of two controls entirely. Do not fall back to the one exact line then.
    public func competingOnPage(_ query: String) -> Bool {
        // A table gives its cells again by column, and a row or cell is often named by the text in it.
        let again = twice()
        let all = nodes.indices.filter { index in
            let node = nodes[index]
            return node.shown != nil && !again.contains(index) && Self.match(query, anyOf: node.names) != nil
                && ancestors(of: index).contains { nodes[$0].role == "AXWebArea" }
        }
        // One with just that name is what a full reading prefers too; a longer one never is.
        if all.contains(where: { index in
            // Name matching drops punctuation, but a rank like “4.” is not an exact OCR line for “4”.
            Self.match(query, anyOf: nodes[index].names) == .exact
                && nodes[index].names.contains { VNCSays.normalize($0) == VNCSays.normalize(query) }
                && control(of: index).map { Self.clicked.contains(nodes[$0].role) || Self.rows.contains(nodes[$0].role) } == true
        }) { return false }
        let holding = Set(all.flatMap(ancestors)).filter { Self.rows.contains(nodes[$0].role) }
        let named = all.filter { !holding.contains($0) && !repeatsLink($0) }
        let controls = Set(named.compactMap(control(of:)))
        guard let one = controls.first else { return false }
        return controls.count > 1 || named.contains { index in
            ["AXStaticText", "AXHeading"].contains(nodes[index].role) && index != one && !ancestors(of: index).contains(one)
        }
    }

    /// Safari reports a linked heading twice. It is neither a rival nor a separate bit of inert text
    /// for OCR to account for. Keep the link itself and every name inside it in the running.
    private func repeatsLink(_ index: Int) -> Bool {
        let heading = nodes[index]
        guard complete, heading.role == "AXHeading", !heading.presses else { return false }
        let children = nodes.filter { $0.parent == index }
        guard children.count == 1, let link = children.first, link.role == "AXLink",
            heading.frame == link.frame, heading.shown == link.shown else { return false }
        return Set(FocusGuard.nonBlank(heading.names)) == Set(FocusGuard.nonBlank(link.names))
    }

    /// Leave out only inert page text, then require the same certainty as if it had never been there.
    public func besideText(_ query: String, loaded: (Int) -> Bool, inert: (Int) -> Bool) -> WebText? {
        guard complete, !hollow else { return nil }
        var copy = self
        var labels: [CGRect] = []
        let staticRoles = ["AXStaticText", "AXHeading"]
        for (i, node) in nodes.enumerated() {
            guard let box = node.shown, staticRoles.contains(node.role), control(of: i) == nil, !repeatsLink(i),
                Self.match(query, anyOf: node.names) != nil else { continue }
            let path = [i] + ancestors(of: i)
            guard let web = path.firstIndex(where: { nodes[$0].role == "AXWebArea" }),
                path.prefix(web).allSatisfy({
                    let part = nodes[$0]
                    return (staticRoles.contains(part.role) || part.role == "AXGroup") && !part.presses
                        && !part.subrole.contains("Label") && !part.subrole.contains("Tab")
                        && !part.subrole.contains("Header") && !part.subrole.contains("Dialog") && inert($0)
                }) else { return nil }
            labels.append(box)
            copy.nodes[i].names = []
            copy.nodes[i].value = ""
        }
        guard !labels.isEmpty, case .success(let target) = copy.certain(query, loaded: loaded),
            !target.wordless, !target.requiresLabel, !target.requiresWhole else { return nil }
        return WebText(target: target, labels: labels)
    }
}

public struct WebText {
    public let target: NamedTarget
    let labels: [CGRect]

    /// Whole-screen OCR can miss the smaller link. Only a separate, checked reading of the control
    /// itself can make up for it. Unknown places and two hits on the control always stop the click.
    public func accounts(for places: [CGPoint], readingControl: Bool) -> Bool {
        let on = places.filter(target.box.contains).count
        return (on == 1 || (readingControl && on == 0)) && places.count > on
            && places.allSatisfy { point in target.box.contains(point) || labels.contains { $0.contains(point) } }
    }
}
