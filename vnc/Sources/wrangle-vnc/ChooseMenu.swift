import AppKit
import CryptoKit
import VNCCore

extension ThisMac {
    private struct Command {
        let heads, items: [MenuChoice.Entry]
        let head, item: AXUIElement
        let path: [String]
    }

    /// Read the app's own menu bar, not the system-wide menu extras or an open pop-up.
    private static func command(_ choice: MenuChoice, allowingMenu: Bool = false) throws -> Command? {
        try checkFront()
        guard allowingMenu || !nativeMenu().open, SystemDialogs.find(front: expected) == nil,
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

    private static func noteTitle(cell: AXUIElement) -> String? {
        var queue = children(cell)
        var visited = 0
        while let item = queue.popLast() {
            visited += 1
            guard visited < 200 else { break }
            if [kAXStaticTextRole, kAXTextFieldRole, kAXTextAreaRole].contains(role(item) ?? "") {
                if let value = attribute(item, kAXValueAttribute) as? String, !value.isEmpty,
                   !value.contains("ICMNoteListCell") {
                    return value
                }
                if let title = attribute(item, kAXTitleAttribute) as? String, !title.isEmpty { return title }
            }
            queue += children(item)
        }
        return nil
    }

    /// A share indicator on the note cell, never a word in the note's own title.
    private static func sharedNote(cell: AXUIElement) -> Bool {
        var queue = children(cell)
        var visited = 0
        while let item = queue.popLast() {
            visited += 1
            guard visited < 200 else { break }
            if ["AXImage", "AXButton"].contains(role(item) ?? "") {
                let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute]
                    .compactMap { attribute(item, $0) as? String }
                if texts.contains(where: { $0.range(of: #"\b(?:shared|share|sharing)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
                    return true
                }
            }
            queue += children(item)
        }
        return false
    }

    /// The same native selection must survive from before the model's first look until the menu press.
    static func recoveryTarget(path: [String]? = nil, words: String? = nil) -> String? {
        let app = AXUIElementCreateApplication(expected)
        guard frontmost() == expected, let bundle = NSRunningApplication(processIdentifier: expected)?.bundleIdentifier,
              let window = element(attribute(app, kAXFocusedWindowAttribute)),
              attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              attribute(window, kAXModalAttribute) as? Bool == false,
              !children(window).contains(where: { role($0) == kAXSheetRole }) else { return nil }
        let identity: String
        switch bundle {
        case "com.apple.Notes":
            let rows = selectedRows(window, roles: [kAXTableRole])
            let allowed = path == nil || path == ["Edit", "Delete Note"] || path == ["Delete"] || path == ["Delete Note"]
            guard allowed,
                  let title = attribute(window, kAXTitleAttribute) as? String,
                  let lock = MenuChoice(menu: "File", item: "Lock Note"), rows.count == 1,
                  let cell = children(rows[0]).first, let note = children(cell).first,
                  let id = attribute(note, kAXIdentifierAttribute) as? String,
                  Recovery.note(title, cells: [id], lockAvailable: (try? command(lock, allowingMenu: true))?.path == ["File", "Lock Note"],
                                shared: sharedNote(cell: cell))
            else { return nil }
            if let words, !words.isEmpty {
                let wanted = words.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
                let noteTitle = noteTitle(cell: cell)?.lowercased() ?? ""
                guard wanted.allSatisfy({ noteTitle.contains($0) }) else { return nil }
            }
            identity = id
        case "com.apple.finder":
            guard path == nil || path == ["File", "Move to Trash"], let file = selectedLocalFile(window) else { return nil }
            identity = file
        default: return nil
        }
        let value = "\(expected):\(bundle):\(identity)"
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func selectedRows(_ window: AXUIElement, roles: Set<String>) -> [AXUIElement] {
        var queue = children(window)
        var found: [AXUIElement] = []
        var visited = 0
        while let item = queue.popLast() {
            visited += 1
            guard visited < 200, let kind = role(item) else { return [] }
            if roles.contains(kind) {
                guard let selected = attribute(item, kAXSelectedRowsAttribute) as? [AXUIElement] else { return [] }
                found += selected.filter { attribute($0, kAXSelectedAttribute) as? Bool == true }
            } else if [kAXGroupRole, kAXSplitGroupRole, kAXScrollAreaRole].contains(kind) {
                queue += children(item)
            }
        }
        return found
    }

    private static func selectedLocalFile(_ window: AXUIElement) -> String? {
        guard let document = attribute(window, kAXDocumentAttribute) as? String, let folder = URL(string: document) else { return nil }
        let matches = selectedRows(window, roles: [kAXOutlineRole, kAXTableRole]).compactMap { row -> String? in
            guard let file = ([row] + children(row) + children(row).flatMap(children))
                .compactMap({ attribute($0, kAXURLAttribute) as? URL }).first,
                  file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
                  Recovery.file([file], home: FileManager.default.homeDirectoryForCurrentUser),
                  file.resolvingSymlinksInPath().path == file.path,
                  let info = try? file.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey, .isRegularFileKey,
                                                               .isUbiquitousItemKey, .fileResourceIdentifierKey]),
                  info.volumeIsLocal == true, info.volumeIsReadOnly == false, info.isRegularFile == true,
                  info.isUbiquitousItem == false, let id = info.fileResourceIdentifier
            else { return nil }
            return "\(file.path):\(id)"
        }
        return matches.count == 1 ? matches[0] : nil
    }

    static func choose(_ choice: MenuChoice) throws -> Int32 {
        limitAccessibility()
        guard let first = try command(choice) else {
            WrangleVNC.output.err("no single enabled command named \(choice.menu) > \(choice.item); nothing was chosen")
            return LocalBatch.unfound
        }
        let reason = OpenMenu.reason(first.path)
        let recover = recoveryToken.flatMap { $0 == recoveryTarget(path: first.path, words: recoveryWords) ? $0 : nil }
        // By the item's own name, which may have an ellipsis that was not said.
        let clip = ClipboardKey(menuItem: first.path[1])
        if strict {
            var reasons: [String?] = [pasteMenuReason(first.item)]
            if recover == nil, refuses(first.path) { reasons.append(reason) }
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
        if let recover, recover != recoveryTarget(path: last.path, words: recoveryWords) {
            throw VNCTransportError("the selection changed; nothing was chosen")
        }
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
