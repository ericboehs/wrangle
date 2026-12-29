import Foundation

/// A single named left click only. Permission to skip hover is never permission
/// to skip the caller's matching, confirmation or front-window checks.
public enum LookOnce {
    public static func eligible(careful: Bool, answered: Bool, menu: Bool, dialog: Bool,
                                button: Int, count: Int, named: Bool) -> Bool {
        named && !careful && !answered && !menu && !dialog && button == 1 && count == 1
    }

    public static func harmless(_ words: [String], address: URL?, refused: NSRegularExpression?) -> Bool {
        guard !FocusGuard.nonBlank(words).isEmpty else { return false }
        var labels = words + [words.joined(separator: " ")]
        if let address {
            guard let decoded = address.absoluteString.removingPercentEncoding else { return false }
            labels += [decoded, decoded.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: #"[^\p{L}]+"#, with: " ", options: .regularExpression)]
        }
        return labels.allSatisfy(SoundMatch.harmless) && refused.map { FocusGuard.risky(labels, refused: $0) == nil } != false
    }

    public static func nearby(_ box: CGRect, _ other: CGRect) -> Bool {
        let gap = min(8, box.height)
        return box.insetBy(dx: -gap, dy: -gap).intersects(other)
    }
}

extension NamedTree {
    /// Check labels as well as addresses of real links, including controls
    /// just outside the OCR crop. Never read a field's contents.
    public func ordinary(at point: CGPoint, refused: NSRegularExpression?, address: (Int) -> URL?) -> Bool {
        guard complete, let index = nodes.indices.last(where: { i in
            let node = nodes[i]
            return node.shown?.contains(point) == true && (Self.controls.contains(node.role) || node.role == "AXStaticText")
        }) else { return false }
        let target = control(of: index) ?? index
        guard let box = nodes[target].shown else { return false }
        for (i, node) in nodes.enumerated() {
            guard let frame = node.shown else { continue }
            if node.role == "AXSheet" || FocusGuard.dialogSubroles.contains(node.subrole) { return false }
            guard (i == target || Self.controls.contains(node.role) || FocusGuard.textRoles.contains(node.role)),
                LookOnce.nearby(box, frame) else { continue }
            if node.subrole == "AXSecureTextField" || FocusGuard.textRoles.contains(node.role) { return false }
            let words = texts(of: i)
            if words.isEmpty && i != target { continue }
            guard LookOnce.harmless(words, address: node.role == "AXLink" ? address(i) : nil, refused: refused) else { return false }
        }
        return true
    }
}
