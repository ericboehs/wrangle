import ApplicationServices
import CoreGraphics
import Foundation

/// What `this-mac --refuse-text` decides from what has the keyboard, kept apart from Accessibility so it can be
/// tested. A press on a focused button or a highlighted menu item runs a command no click check ever read.
public enum FocusGuard {
    public enum Input: Equatable, Sendable {
        /// Return or Space: they press whatever has the keyboard.
        case press
        /// Delete or BackSpace: outside a text field they delete the selected message, note or event.
        case erase
        /// Typed text: outside a text field a letter can be a shortcut, such as # in Gmail.
        case type
    }

    public static let clearReason = "this key or typing after select all replaces everything"

    public static func canClear(role: String?, editable: Bool, password: Bool, bundle: String?) -> Bool {
        guard let bundle, !bundle.isEmpty, editable, !password,
              role == "AXTextArea" || role == "AXTextField" else { return false }
        return !["com.apple.mail", "com.apple.finder", "com.apple.ichat", "com.apple.messages"].contains(bundle.lowercased())
    }

    public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// What a key needs checked. Nil with Command or Control held: that is a shortcut, which the agent's guard
    /// lists. Any other key that is not Return, Space, Delete or a named key types a character, which a web app
    /// such as Gmail takes as a command (e archives, # deletes), so it must go into a text field.
    public static func input(forKey keysyms: [UInt32]) -> Input? {
        guard let last = keysyms.last, !keysyms.contains(Keysyms.meta), !keysyms.contains(Keysyms.control)
        else { return nil }
        switch last {
        case Keysyms.return, 0x20: return .press
        case Keysyms.backspace, Keysyms.delete: return .erase
        case 0xFF00...0xFFFF: return .press
        default: return .type
        }
    }

    /// A browser's address field navigates whatever is put in it, even with no Return: a suggestion is a click.
    public static let addressIdentifiers: Set<String> = ["WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"]
    public static let addressLabels = ["address and search bar", "search or enter address", "search or enter url",
                                       "smart search field", "address bar", "or enter address"]

    public static func isAddressField(identifier: String?, texts: [String]) -> Bool {
        if let identifier, addressIdentifiers.contains(identifier) { return true }
        return texts.contains { text in addressLabels.contains { text.lowercased().contains($0) } }
    }

    /// After Command+Tab, Q or H another app is rightly in front. An agent run (strict) stays pinned instead; a
    /// plain voice command, which also passes --require-front, must still re-read it.
    public static func rereadsFront(strict: Bool, keysyms: [UInt32]) -> Bool {
        guard !strict, keysyms.contains(Keysyms.meta), let last = keysyms.last else { return false }
        return [Keysyms.tab, 0x71, 0x68].contains(last)
    }

    /// Nil when allowed, else the reason. `role` is nil when nothing could be read, which refuses: fail closed.
    /// `risky: false` leaves out the risky label, which the caller may put to the user instead.
    public static func refusal(_ input: Input, role: String?, texts: [String], refused: NSRegularExpression,
                               identifier: String? = nil, risky checksLabel: Bool = true) -> String?
    {
        guard let role else { return "cannot tell what has the keyboard" }
        if isAddressField(identifier: identifier, texts: texts) {
            return "the browser's address field has the keyboard; open ADDRESS goes to a page"
        }
        if input != .press, !textRoles.contains(role) {
            return input == .erase ? "Delete only goes to a text field, not \(role)"
                : "text only goes to a text field, not \(role)"
        }
        guard checksLabel else { return nil }
        return reason("what has the keyboard reads", texts: texts, refused: refused)
    }

    /// A terminal inside a page or an app, by the name xterm.js gives its field: what is typed there can run.
    public static func isTerminal(_ names: [String]) -> Bool {
        names.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("terminal input") }
    }

    /// A draft may replace text selected even before the agent started. Read the range, not its contents.
    public static func draftReasons(names: [String], selected: CFRange?) -> [String] {
        var reasons: [String] = []
        if AgentPointer.namesSecret(names) {
            reasons.append("this field may hold a secret (#\(tag(names)))")
        }
        if let selected, selected.length > 0 {
            reasons.append("typing replaces selected text (#\(tag(names + ["\(selected.location):\(selected.length)"])))")
        }
        return reasons
    }

    /// The most a quoted risky word may be, so screen text can never write the question.
    public static let quoteLimit = 40

    /// Only the risky word itself, on one line, capped, with any control, format or separator character shown
    /// as its code: a page can put anything in a label, and the question must say only what the guard says.
    public static func quote(_ text: String) -> String {
        var out = ""
        var count = 0
        for scalar in text.unicodeScalars {
            let shown: String
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                shown = String(format: "\\u{%X}", scalar.value)
            default:
                shown = scalar == "\"" ? "\\\"" : scalar == "\\" ? "\\\\" : String(scalar)
            }
            if count >= quoteLimit { return out + "…" }
            out += shown
            count += 1
        }
        return out
    }

    /// An AskFirst reason the user already said yes to, word for word, for this one step. Anything else is asked
    /// again. Only reasons that may be asked ever reach this: the never-allowed refusals do not.
    public static func waived(_ reason: String, allowed: [String]) -> Bool {
        allowed.contains(reason)
    }

    /// Return in a dialog presses its default button, whatever has the keyboard: its label is read too.
    public static func defaultButtonRefusal(_ buttons: [[String]], refused: NSRegularExpression) -> String? {
        guard let texts = buttons.first(where: { risky($0, refused: refused) != nil }) else { return nil }
        return reason("Return would press the default button", texts: texts, refused: refused)
    }

    /// The most risky words one reason quotes.
    public static let wordLimit = 4

    /// Every distinct risky word across the texts, in order, deduplicated without regard to case, each quoted
    /// and capped. Never the whole text. Nil when none matches.
    public static func risky(_ texts: [String], refused: NSRegularExpression) -> String? {
        var seen: Set<String> = []
        var words: [String] = []
        var more = false
        for text in texts {
            for match in refused.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text), !range.isEmpty else { continue }
                let word = String(text[range])
                guard seen.insert(word.lowercased()).inserted else { continue }
                if words.count == wordLimit { more = true; break }
                words.append("\"\(quote(word))\"")
            }
        }
        guard !words.isEmpty else { return nil }
        return words.joined(separator: ", ") + (more ? ", …" : "")
    }

    /// A short, stable tag of the whole texts, so a yes is tied to that one control: "Delete" and
    /// "Delete account" read alike but tag apart. Case and runs of space are ignored, so the same label read
    /// again gives the same tag. FNV-1a, not Swift's Hasher, which differs from run to run.
    public static func tag(_ texts: [String]) -> String {
        let joined = texts.map { quoteLine($0).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .joined(separator: "\n")
        var hash: UInt32 = 0x811C_9DC5
        for byte in joined.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return String(format: "%06x", hash & 0xFF_FFFF)
    }

    /// `prefix "Word", "Other" (#tag)`, or nil when nothing is risky. `tagged` are the texts the tag is made
    /// from, when another reading of the same control is steadier than `texts` (accessibility over OCR).
    public static func reason(_ prefix: String, texts: [String], refused: NSRegularExpression,
                              tagged: [String]? = nil) -> String?
    {
        risky(texts, refused: refused).map { "\(prefix) \($0) (#\(tag(tagged ?? texts)))" }
    }

    /// The reasons found that the user has not said yes to, word for word, once each and in order.
    public static func unwaived(_ reasons: [String?], allowed: [String]) -> [String] {
        var seen: Set<String> = []
        return reasons.compactMap { $0 }.filter { !waived($0, allowed: allowed) && seen.insert($0).inserted }
    }

    /// The one line that puts reasons to the user: `Asks: ["…", …]`, JSON, so no reason can split or add one.
    public static func askLine(_ reasons: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let json = (try? encoder.encode(reasons)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return "Asks: " + json
    }

    /// `this-mac --check-only` only ever reads: an agent run (strict, pinned to the app in front, named) of
    /// exactly one step, with no waiver to apply and no picture to save.
    public static func checkOnlyUsable(strict: Bool, pinned: Bool, app: Bool, waivers: Int, shot: Bool,
                                       steps: Int?) -> Bool
    {
        strict && pinned && app && waivers == 0 && !shot && steps == 1
    }

    public enum Verdict: Equatable, Sendable {
        case proceed
        case ask(String)
        case block(String)
    }

    /// Every reason found must be one the user said yes to; one waived reason never lets another through.
    /// `askable`: nothing of the step was sent yet. Once something was, a reason is not asked but blocks, and a
    /// waiver holds only while the same element is the one that was checked first (`same`).
    public static func verdict(_ reasons: [String?], allowed: [String], askable: Bool, same: Bool = true) -> Verdict {
        let found = reasons.compactMap { $0 }
        guard !found.isEmpty else { return .proceed }
        let open = found.first { !waived($0, allowed: allowed) }
        if open == nil, askable || same { return .proceed }
        let reason = open ?? found[0]
        return askable ? .ask(reason) : .block(reason)
    }
}

/// Keys and the mouse button this process holds down, so that a TERM in the middle of a press lets them go.
public struct HeldInput: Equatable, Sendable {
    public private(set) var keys: [Int] = []
    public private(set) var button: Int?

    public init() {}

    public mutating func key(_ code: Int, down: Bool) {
        keys.removeAll { $0 == code }
        if down { keys.append(code) }
    }

    public mutating func mouse(_ button: Int, down: Bool) {
        self.button = down ? button : nil
    }

    /// Last pressed first, as a person lets go.
    public var releases: [Int] { keys.reversed() }
}

/// Why nothing was sent: the program Wrangle runs in may not control the Mac. macOS 27.3 has no Accessibility under
/// Privacy & Security any more: the same list has another name there.
public let mayNotControl = "this terminal may not control the Mac: allow it in System Settings > Privacy & Security > "
    + "Accessibility (or System & App Protection Override)"

/// Chromium and Electron apps build their accessibility tree only when asked; until then what has the keyboard
/// reads as nothing, or as the whole page. Tries each attribute until one is accepted.
public enum AccessibilityWake {
    public static let attributes = ["AXManualAccessibility", "AXEnhancedUserInterface"]

    /// `set` sets one attribute to true and says whether the app took it. Returns the one that took.
    @discardableResult
    public static func wake(set: (String) -> Bool) -> String? {
        attributes.first(where: set)
    }
}

/// Opening an app by another name than its own (a localized name, an alias) is fine for plain requests; the
/// agent's runs, which a model names, must use the app's own file name.
public func aliasRefused(asked: String, fileName: String, strict: Bool) -> Bool {
    strict && fileName.caseInsensitiveCompare(asked) != .orderedSame
}

/// `this-mac --front-name`: the name, then the bundle identifier, which does not change with the language. Then,
/// when they could be read, the front window's title and the focused element's role and identifier, which the
/// agent's yes is bound to. Each on one line.
public func frontDescription(name: String, bundle: String?, window: String? = nil, role: String? = nil,
                             identifier: String? = nil) -> String
{
    let line = { (text: String?) in FocusGuard.quoteLine(text ?? "") }
    let head = "\(line(name))\n\(line(bundle))"
    guard window != nil || role != nil || identifier != nil else { return head }
    return [head, line(window), line(role), line(identifier)].joined(separator: "\n")
}

extension FocusGuard {
    /// Any text kept to one line: line breaks and other control characters become spaces.
    public static func quoteLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: " "
            default: $0
            }
        }))
    }
}

/// Generic buttons (OK, Yes, Continue…) say nothing of what they do: the dialog around one is read instead, and
/// only a risky word there asks. A dialog that cannot be read asks too: fail closed.
extension FocusGuard {
    public static let generic = try! NSRegularExpression(
        pattern: #"(?i)\b(?:ok|okay|yes|continue|confirm|accept|agree|approve|proceed|sure|i\s+understand|got\s+it)\b"#)

    public static func isGeneric(_ texts: [String]) -> Bool {
        texts.contains { generic.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }

    public static func nonBlank(_ texts: [String]) -> [String] {
        texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// What a control says: its accessibility text that is not blank, and always the OCR lines where it is, so a
    /// blank title and description never hide an "OK" drawn on screen.
    public static func controlWords(said: [String], lines: [String]) -> [String] {
        nonBlank(said) + nonBlank(lines)
    }

    /// Nil when the control is not generic, is risky by itself (its own reason covers it) or its dialog says
    /// nothing risky. `dialog` is read only when needed; nil, or no text, when it could not be read. The tag is
    /// made from the control and the risky words alone, so OCR reading the rest a little differently does not ask again.
    public static func dialogReason(_ prefix: String, control: [String], dialog: () -> [String]?,
                                    refused: NSRegularExpression) -> String?
    {
        guard isGeneric(control), risky(control, refused: refused) == nil else { return nil }
        let button = risky(control, refused: generic) ?? "\"?\""
        guard let dialog = dialog(), !nonBlank(dialog).isEmpty
        else { return "\(prefix) \(button) in a dialog that cannot be read (#\(tag(control)))" }
        guard let words = risky(dialog, refused: refused) else { return nil }
        return "\(prefix) \(button) in a dialog that reads \(words) (#\(tag(control + [words.lowercased()])))"
    }

    public static func dialogReason(_ prefix: String, control: [String], dialog: [String]?,
                                    refused: NSRegularExpression) -> String?
    {
        dialogReason(prefix, control: control, dialog: { dialog }, refused: refused)
    }

    public static let dialogSubroles: Set<String> = ["AXDialog", "AXSystemDialog", "AXFloatingWindow",
                                                     "AXApplicationDialog", "AXApplicationAlertDialog"]
    public static let groupRoles: Set<String> = ["AXGroup", "AXForm"]

    /// Which of a control's ancestors (nearest first) is its dialog: the nearest sheet, dialog or alert. On a web
    /// page, whose window always holds risky words somewhere, the nearest group with a message of its own (see
    /// `messages`) before the web area; else the web area. Else the window. Nil when none is found (unreadable: ask).
    public static func dialogIndex(_ ancestors: [(role: String?, subrole: String?)], hasText: (Int) -> Bool) -> Int? {
        var group: Int?
        for (index, node) in ancestors.enumerated() {
            if node.role == "AXSheet" || dialogSubroles.contains(node.subrole ?? "") { return index }
            if node.role == "AXWebArea" { return group ?? index }
            if group == nil, groupRoles.contains(node.role ?? ""), hasText(index) { group = index }
            if node.role == "AXWindow" { return index }
        }
        return nil
    }

    /// Only Return and Space press a focused button: Tab, arrows and the rest move the focus and are not judged by
    /// the dialog around it.
    public static func activates(_ keysyms: [UInt32]) -> Bool {
        guard let last = keysyms.last, !keysyms.contains(Keysyms.meta), !keysyms.contains(Keysyms.control)
        else { return false }
        return last == Keysyms.return || last == 0x20
    }

    /// The nearest true dialog among a control's ancestors (nearest first): a sheet or a dialog subrole, not a
    /// window and not a web page's group. Safari's confirm() is such a group inside the tab, with no default button
    /// that accessibility names, so Return is judged by every button in it.
    public static func modalIndex(_ ancestors: [(role: String?, subrole: String?)]) -> Int? {
        ancestors.firstIndex { $0.role == "AXSheet" || ($0.role != "AXWindow" && dialogSubroles.contains($0.subrole ?? "")) }
    }

    /// What each button in a dialog says, from a walk of it: the texts of every button, one list per button.
    public static func buttons(_ items: [DialogItem]) -> [[String]] {
        items.filter { $0.role == "AXButton" }.map { nonBlank($0.texts) }.filter { !$0.isEmpty }
    }

    /// The visible part of a web area: its frame cut to every ancestor's (the scroll area shows only a part).
    public static func visible(_ frame: CGRect, within outer: [CGRect]) -> CGRect? {
        let cut = outer.reduce(frame) { $0.intersection($1) }
        return cut.isNull || cut.isEmpty ? nil : cut
    }

    /// One element read inside a dialog: its role, what it says, and whether it sits inside a control.
    public struct DialogItem: Equatable, Sendable {
        public var role: String?
        public var texts: [String]
        public var inControl: Bool
        public init(role: String?, texts: [String], inControl: Bool = false) {
            self.role = role
            self.texts = texts
            self.inControl = inControl
        }
    }

    public static let controlRoles: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton",
                                                   "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXMenuBarItem"]
    public static let messageRoles: Set<String> = ["AXStaticText", "AXHeading", "AXTextArea", "AXTextField"]

    /// The message of a group: static text, headings and text areas not inside a button or link. A sibling
    /// "Cancel" is a button, not a message, so a footer row of buttons is never taken for the dialog.
    public static func messages(_ items: [DialogItem]) -> [String] {
        items.filter { !$0.inControl && messageRoles.contains($0.role ?? "") }.flatMap { nonBlank($0.texts) }
    }

    /// Which attributes are read of an element. In a dialog, a text role's value is read too: a read-only text
    /// area may hold the message (it only ever over-asks). Elsewhere a text field's value is the user's own text.
    public static func textAttributes(role: String?, inDialog: Bool) -> [String] {
        let names = ["AXTitle", "AXDescription", "AXHelp"]
        return inDialog || !textRoles.contains(role ?? "") ? names + ["AXValue"] : names
    }

    /// A breadth-first walk of at most `limit` elements that stops when `expired`. `complete` is false when
    /// anything was left unread, which the caller treats as unreadable.
    public static func walk<Node>(_ root: Node, limit: Int, children: (Node) -> [Node], read: (Node, Bool) -> DialogItem,
                                  expired: () -> Bool) -> (items: [DialogItem], complete: Bool)
    {
        var queue: [(node: Node, inControl: Bool)] = [(root, false)]
        var items: [DialogItem] = []
        var index = 0
        while index < queue.count {
            if index >= limit || expired() { return (items, false) }
            let (node, inControl) = queue[index]
            index += 1
            let item = read(node, inControl)
            items.append(item)
            let below = inControl || controlRoles.contains(item.role ?? "")
            queue += children(node).map { ($0, below) }
        }
        return (items, true)
    }

    /// What a dialog says, from accessibility and the OCR lines inside it together, or nil when unreadable: a
    /// walk left incomplete, or nothing beyond the dialog's title and its buttons' labels (the message is drawn).
    public static func dialogText(items: [DialogItem], complete: Bool, lines: [String], title: [String] = []) -> [String]? {
        guard complete else { return nil }
        let all = items.flatMap { nonBlank($0.texts) } + nonBlank(lines)
        let fixed = Set((items.filter { controlRoles.contains($0.role ?? "") || $0.inControl }.flatMap(\.texts) + title)
            .map(normal))
        let content = all.filter { !fixed.contains(normal($0)) && !buttonWords.contains(normal($0)) }
        return content.isEmpty ? nil : all
    }

    private static func normal(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Labels a button row is made of: OCR reading only these has not read the message.
    static let buttonWords: Set<String> = ["ok", "okay", "yes", "continue", "confirm", "accept", "agree", "approve",
                                           "proceed", "sure", "i understand", "got it", "cancel", "close", "no",
                                           "not now", "dismiss"]

    /// OCR lines wholly inside a rectangle of the picture: the fallback text of a dialog.
    public static func lines(_ lines: [OCRLine], inside rect: CGRect) -> [String] {
        let outer = rect.insetBy(dx: -2, dy: -2)
        return lines.filter { (line: OCRLine) -> Bool in
            outer.contains(CGRect(x: Double(line.x), y: Double(line.y), width: Double(line.w), height: Double(line.h)))
        }.map(\.text)
    }
}

/// The agent presses Command-V only when the user said to paste (its guard) and the clipboard is not marked secret
/// (`ClipboardKey`). A menu item that pastes or auto-fills passes neither check, so it asks with its own reason. Ordinary buttons and links that say paste are not menu items.
extension FocusGuard {
    public static let pasteTitle = try! NSRegularExpression(pattern: #"(?i)\b(?:paste|auto-?\s?fill)\b"#)
    /// kAXMenuItemModifierNoCommand: the item's shortcut has no Command.
    public static let noCommandModifier = 8

    public static func pasteMenuReason(role: String?, title: String?, commandChar: String?,
                                       modifiers: Int?) -> String?
    {
        guard role == "AXMenuItem" else { return nil }
        let title = title ?? ""
        let titled = pasteTitle.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        let commandV = commandChar?.lowercased() == "v" && (modifiers ?? 0) & noCommandModifier == 0
        guard titled || commandV else { return nil }
        return "the menu item \"\(quote(title))\" pastes or auto-fills what nobody can see (#\(tag([title, commandV ? "cmd-v" : ""])))"
    }
}

/// An accessibility attribute is whatever the app returns: only a real AXValue is read as a point or size.
public func axValue(_ value: CFTypeRef?) -> AXValue? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    return (value as! AXValue)
}
