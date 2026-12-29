import Foundation

/// A single named left click only. Permission to skip hover is never permission
/// to skip the caller's matching, confirmation or front-window checks.
public enum LookOnce {
    public static func eligible(careful: Bool, answered: Bool, menu: Bool, dialog: Bool,
                                button: Int, count: Int, named: Bool) -> Bool {
        named && !careful && !answered && !menu && !dialog && button == 1 && count == 1
    }

    public static func pointer(from start: CGPoint, now: CGPoint, ours: CGPoint?) -> Bool {
        PointerHome.near(start, now) || ours.map { PointerHome.near($0, now) } == true
    }

    public static func receives(top: pid_t?, expected: pid_t, other: pid_t?) -> Bool {
        top == expected || (top != nil && other == nil)
    }

    public static func needsHover(answered: Bool, age: Duration) -> Bool {
        !answered && age > .milliseconds(500)
    }

    public static func allowsClock(answered: Bool, words: [String], address: URL?, refused: NSRegularExpression?) -> Bool {
        !answered && harmless(words, address: address, refused: refused)
    }

    // These words change only how we check the click, never what asks for confirmation.
    private static let careful: Set<Substring> = Set("""
        save apply close block follow
        löschen entfernen kaufen senden abschicken bezahlen zahlen abbestellen abmelden kündigen
        supprimer effacer acheter envoyer payer désabonner désinscrire désabonnement
        eliminar borrar comprar enviar pagar cancelar desuscribirse baja
        excluir apagar remover cancelar descadastrar desinscrever
        elimina eliminare cancella cancellare acquista acquistare compra comprare invia inviare paga pagare annulla disiscriviti
        verwijderen wissen kopen verzenden versturen sturen betalen afmelden uitschrijven opzeggen
        """.split(whereSeparator: \.isWhitespace))

    public static func harmless(_ words: [String], address: URL?, refused: NSRegularExpression?) -> Bool {
        guard !FocusGuard.nonBlank(words).isEmpty else { return false }
        var labels = words + [words.joined(separator: " ")]
        if let address {
            guard ["http", "https"].contains(address.scheme?.lowercased() ?? ""), address.fragment != "",
                let decoded = address.absoluteString.removingPercentEncoding else { return false }
            labels += [decoded, decoded.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: #"[^\p{L}]+"#, with: " ", options: .regularExpression)]
        }
        return labels.allSatisfy { label in
            !label.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: careful.contains) && SoundMatch.harmless(label)
        } && refused.map { FocusGuard.risky(labels, refused: $0) == nil } != false
    }

    public static func nearby(_ box: CGRect, _ other: CGRect) -> Bool {
        max(other.minX - box.maxX, box.minX - other.maxX) <= 16
            && max(other.minY - box.maxY, box.minY - other.maxY) <= min(24, box.height)
    }
}

extension NamedTree {
    /// Check labels as well as addresses of real links, including controls
    /// just outside the OCR crop. Never read a field's contents.
    public func ordinary(at point: CGPoint, nativeHit: Int? = nil, refused: NSRegularExpression?, address: (Int) -> URL?) -> Bool {
        guard complete, let index = nativeHit ?? nodes.indices.last(where: { i in
            let node = nodes[i]
            guard node.shown?.contains(point) == true else { return false }
            if Self.controls.contains(node.role) || node.role == "AXStaticText" { return true }
            // Finder icons and native sidebars can be named images, groups or rows.
            // Never promote a web layout group into a named control.
            return (Self.rows.contains(node.role) || ["AXImage", "AXGroup"].contains(node.role))
                && !FocusGuard.nonBlank(node.names).isEmpty
                && !ancestors(of: i).contains { nodes[$0].role == "AXWebArea" }
        }) else { return false }
        guard nodes.indices.contains(index) else { return false }
        let target = control(of: index) ?? index
        guard var box = nodes[target].shown, !["AXMenuButton", "AXPopUpButton", "AXMenuItem", "AXMenuBarItem"].contains(nodes[target].role)
        else { return false }
        if !box.contains(point) {
            // Finder's AXImage answers for its caption below the icon, outside AXSize.
            guard nativeHit == index, nodes[index].role == "AXImage", box.insetBy(dx: -16, dy: -24).contains(point) else { return false }
            box = box.union(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
        }
        let sidebar = nativeHit != nil && nodes[target].role == "AXCell" && ancestors(of: target).contains { nodes[$0].role == "AXOutline" }
        for (i, node) in nodes.enumerated() {
            guard let frame = node.shown else { continue }
            if node.role == "AXSheet" || (FocusGuard.dialogSubroles.contains(node.subrole) && (node.modal || frame.contains(point))) { return false }
            guard (i == target || node.presses || Self.controls.contains(node.role) || FocusGuard.textRoles.contains(node.role)),
                LookOnce.nearby(box, frame) else { continue }
            if node.subrole == "AXSecureTextField" { return false }
            if FocusGuard.textRoles.contains(node.role) {
                // Notes exposes a folder caption as a text field in a named outline cell.
                // The hit and final check both identify the cell, never the field value.
                guard sidebar, node.role == "AXTextField", ancestors(of: i).contains(where: { nodes[$0].role == "AXCell" }),
                    ancestors(of: i).contains(where: { nodes[$0].role == "AXOutline" }) else { return false }
                continue
            }
            let words = texts(of: i)
            let url = node.role == "AXLink" ? address(i) : nil
            if node.role == "AXLink" {
                guard let url, let page = ancestors(of: i).first(where: { nodes[$0].role == "AXWebArea" }),
                    ClickPlace.leads(url, from: address(page)) else { return false }
            }
            guard LookOnce.harmless(words, address: url, refused: refused) else { return false }
        }
        return true
    }
}
