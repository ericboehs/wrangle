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

    /// Nil when allowed, else the reason. `role` is nil when nothing could be read, which refuses: fail closed.
    public static func refusal(_ input: Input, role: String?, texts: [String], refused: NSRegularExpression)
        -> String?
    {
        guard let role else { return "cannot tell what has the keyboard" }
        if input != .press, !textRoles.contains(role) {
            return input == .erase ? "Delete only goes to a text field, not \(role)"
                : "text only goes to a text field, not \(role)"
        }
        return risky(texts, refused: refused).map { "what has the keyboard reads \"\($0)\"" }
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

/// `this-mac --front-name`: the name, then the bundle identifier, which does not change with the language.
public func frontDescription(name: String, bundle: String?) -> String {
    "\(name)\n\(bundle ?? "")"
}
