import AppKit
import VNCCore

extension ThisMac {
    private struct Command {
        let heads, items: [MenuChoice.Entry]
        let head, item: AXUIElement
        let path: [String]
    }

    /// Read the app's own menu bar, not the system-wide menu extras or an open pop-up.
    private static func command(_ choice: MenuChoice) throws -> Command? {
        try checkFront()
        guard !nativeMenu().open, SystemDialogs.find(front: expected) == nil,
              !SystemDialogs.passwordPrompt(front: expected) else {
            throw VNCTransportError("a menu or prompt is open; nothing was chosen")
        }
        func entries(_ elements: [AXUIElement]) -> [MenuChoice.Entry] {
            elements.map { MenuChoice.Entry(attribute($0, kAXTitleAttribute) as? String ?? "",
                                             enabled: attribute($0, kAXEnabledAttribute) as? Bool == true) }
        }
        let app = AXUIElementCreateApplication(expected)
        guard let bar = element(attribute(app, kAXMenuBarAttribute)), role(bar) == kAXMenuBarRole else { return nil }
        let heads = children(bar), titles = entries(heads)
        guard let h = choice.index(in: titles, bar: true), role(heads[h]) == kAXMenuBarItemRole else { return nil }
        let menus = children(heads[h])
        guard menus.count == 1, role(menus[0]) == kAXMenuRole else { return nil }
        let items = children(menus[0]), labels = entries(items)
        if choice.isOff(in: labels) { throw VNCTransportError("“\(choice.item)” is grey in the \(choice.menu) menu right now; nothing was chosen") }
        guard let i = choice.index(in: labels, bar: false), role(items[i]) == kAXMenuItemRole,
              children(items[i]).isEmpty, attribute(items[i], kAXHiddenAttribute) as? Bool != true else { return nil }
        return Command(heads: titles, items: labels, head: heads[h], item: items[i], path: [titles[h].title, labels[i].title])
    }

    static func choose(_ choice: MenuChoice) throws -> Int32 {
        limitAccessibility()
        guard let first = try command(choice) else {
            WrangleVNC.output.err("no single enabled command named \(choice.menu) > \(choice.item); nothing was chosen")
            return LocalBatch.unfound
        }
        let reason = OpenMenu.reason(first.path)
        // By the item's own name, which may have an ellipsis that was not said.
        let clip = ClipboardKey(menuItem: first.path[1])
        if strict {
            var reasons: [String?] = [pasteMenuReason(first.item)]
            if refuses(first.path) { reasons.append(reason) }
            if let clip { reasons += try clipboardReasons(clip) }
            try askAll(reasons.compactMap { $0 })
        }
        if clip == .paste { try checkPasteTarget() }
        if checkOnly { return 0 }
        try checkSiteBeforeInput()
        guard let last = try command(choice), CFEqual(first.head, last.head), CFEqual(first.item, last.item),
              choice.unchanged(first.heads, last.heads, bar: true), choice.unchanged(first.items, last.items, bar: false),
              attribute(last.item, kAXEnabledAttribute) as? Bool == true,
              attribute(last.item, kAXTitleAttribute) as? String == first.path.last else {
            throw VNCTransportError("the menu changed; nothing was chosen")
        }
        if clip == .paste { try checkPasteTarget() }
        try checkFront()
        // A timeout may mean that the command ran. Never press again or suggest a retry.
        let pressed = AXUIElementPerformAction(last.item, kAXPressAction as CFString)
        markInputSent()
        guard pressed == .success else {
            WrangleVNC.output.err("the menu press could not be confirmed; do not try again")
            return LocalBatch.unconfirmed
        }
        print("step 1 chose \(first.path.map(FocusGuard.quoteLine).joined(separator: " > ")) ok")
        // Accessibility only says that the press arrived.
        if strict { print("look to see what it did") }
        return 0
    }
}
