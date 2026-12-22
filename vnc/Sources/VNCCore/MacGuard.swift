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
        return risky(texts, refused: refused).map { "what has the keyboard reads \"\($0)\"" }
    }

    /// Return in a dialog presses its default button, whatever has the keyboard: its label is read too.
    public static func defaultButtonRefusal(_ buttons: [[String]], refused: NSRegularExpression) -> String? {
        buttons.lazy.compactMap { risky($0, refused: refused) }.first.map {
            "Return would press the default button \"\($0)\""
        }
    }

    /// The first text that matches, if any.
    public static func risky(_ texts: [String], refused: NSRegularExpression) -> String? {
        texts.first { refused.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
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

/// `this-mac --front-name`: the name, then the bundle identifier, which does not change with the language.
public func frontDescription(name: String, bundle: String?) -> String {
    "\(name)\n\(bundle ?? "")"
}
