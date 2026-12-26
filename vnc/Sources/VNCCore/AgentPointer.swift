import Foundation

/// What the watcher's overlay (lib/wrangle/macos/overlay.swift) is told while `this-mac` works: its blue pointer
/// jumps to a click, and a caption shows keys and typed text. The overlay is a program of its own, whose windows
/// take no clicks and no focus. Purely visual: nothing here posts input, and with no overlay every line is dropped.
public struct AgentPointer: Sendable {
    let path: String
    let enabled: Bool
    /// With WRANGLE_POINTER_WARP=1 there is no blue pointer: the real one goes to the click by itself.
    let glides: Bool
    /// How long a glide takes, and so how long a click waits for it. By default it jumps there, and nothing waits.
    public let milliseconds: Int
    /// The overlay was started for this very request, so its first line may wait a moment for it.
    let starting: Bool

    public init(environment: [String: String]) {
        path = environment["WRANGLE_OVERLAY_FIFO"]
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("wrangle-overlay.fifo").path
        enabled = environment["WRANGLE_SHOW_POINTER"] != "0"
        glides = environment["WRANGLE_POINTER_WARP"] != "1"
        milliseconds = min(max(environment["WRANGLE_POINTER_MS"].flatMap { Int($0) } ?? 0, 0), 2000)
        starting = environment["WRANGLE_OVERLAY_STARTING"] == "1"
    }

    /// How long the first line waits for an overlay that is starting.
    public var patience: TimeInterval { enabled && starting ? 0.3 : 0 }

    /// Whether there is an overlay to tell.
    public var ready: Bool {
        guard let descriptor = connect() else { return false }
        close(descriptor)
        return true
    }

    /// True when the pointer is on its way, so the click should wait `milliseconds`.
    public func move(to point: CGPoint) -> Bool {
        glides && send("move \(Int(point.x.rounded())) \(Int(point.y.rounded())) \(milliseconds)")
    }

    /// The blue pointer is up, or can be, so the macOS one would be a second one.
    public var leads: Bool { glides && ready }

    /// How long the overlay shows it after a move (agentIdleSeconds there).
    public var shown: TimeInterval { Double(milliseconds) / 1000 + 5 }

    /// The mouse is the user's again: the blue pointer goes now.
    public func rest() { if glides { send("rest") } }

    public func click(at point: CGPoint) { send("click \(Int(point.x.rounded())) \(Int(point.y.rounded()))") }
    /// A press by accessibility: the pointer goes there, ripples and is gone after a second, and nobody waits for it.
    public func press(at point: CGPoint) {
        send("\(glides ? "press" : "click") \(Int(point.x.rounded())) \(Int(point.y.rounded()))")
    }
    public func scroll(up: Bool) { send(up ? "scroll up" : "scroll down") }
    public func keys(_ caption: String) { send("keys " + caption) }

    private func connect() -> Int32? {
        guard enabled else { return nil }
        let descriptor = open(path, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFIFO else {
            close(descriptor)
            return nil
        }
        // An overlay that quits just now must not take this program with it.
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
        return descriptor
    }

    @discardableResult
    private func send(_ line: String) -> Bool {
        guard let descriptor = connect() else { return false }
        defer { close(descriptor) }
        // The overlay reads one line per event, so a line break must never get into one.
        let bytes = Array((Self.flat(line) + "\n").utf8)
        return write(descriptor, bytes, bytes.count) == bytes.count
    }

    private static func flat(_ text: String) -> String {
        var flat = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { flat.append(scalar.properties.generalCategory == .control ? " " : scalar) }
        return String(flat)
    }

    // MARK: Captions

    /// The text, or only its length when the field is secret or could not be read. Only up to the first Tab or
    /// Return: what comes after may go into another field, which could be a password's.
    public static func caption(typed text: String, secret: Bool) -> String {
        let first = text.prefix { $0 != "\t" && !$0.isNewline }
        guard !secret, !first.isEmpty else { return "typed \(text.count) chars" }
        return "⌨ " + flat(String(first.prefix(80))) + (first.count < text.count ? "…" : "")
    }

    private static let named: [UInt32: (symbol: String, name: String)] = [
        Keysyms.return: ("⏎", "Return"), Keysyms.escape: ("⎋", "Escape"), Keysyms.tab: ("⇥", "Tab"),
        Keysyms.backspace: ("⌫", "Delete"), Keysyms.delete: ("⌦", "Forward Delete"), 0x20: ("␣", "Space"),
        Keysyms.up: ("↑", ""), Keysyms.down: ("↓", ""), Keysyms.left: ("←", ""), Keysyms.right: ("→", ""),
        Keysyms.home: ("↖", "Home"), Keysyms.end: ("↘", "End"),
        Keysyms.pageUp: ("⇞", "Page Up"), Keysyms.pageDown: ("⇟", "Page Down"),
    ]
    private static let modifiers: [(keysym: UInt32, symbol: String)] = [
        (Keysyms.control, "⌃"), (Keysyms.alt, "⌥"), (Keysyms.shift, "⇧"), (Keysyms.meta, "⌘"),
    ]

    /// Whether a key puts a character of its own into a field.
    public static func types(_ keysyms: [UInt32]) -> Bool {
        guard let last = keysyms.last, !keysyms.contains(Keysyms.meta), !keysyms.contains(Keysyms.control) else { return false }
        return !(0xFF00...0xFFFF).contains(last)
    }

    /// A key as a Mac menu writes it: "⌘T", "⇧⌘N", or by name on its own, "⏎ Return".
    /// A character typed as a key follows the rule for typed text.
    public static func caption(key keysyms: [UInt32], secret: Bool) -> String {
        guard let last = keysyms.last else { return "" }
        if secret, types(keysyms) { return "typed 1 chars" }
        let held = modifiers.filter { keysyms.dropLast().contains($0.keysym) }.map(\.symbol).joined()
        if let key = named[last] {
            return held.isEmpty && !key.name.isEmpty ? "\(key.symbol) \(key.name)" : held + key.symbol
        }
        if (Keysyms.f1...Keysyms.f12).contains(last) { return held + "F\(last - Keysyms.f1 + 1)" }
        let scalar = Unicode.Scalar(last >= 0x0100_0000 ? last - 0x0100_0000 : last)
        let character = scalar.map { String(Character($0)) } ?? ""
        return held + (held.isEmpty ? character : character.uppercased())
    }

    /// A field named like a password is treated as one, as the desktop driver does.
    public static func namesSecret(_ texts: [String]) -> Bool {
        texts.contains { text in
            // "apiKey" and "card-number" are words too.
            let words = text.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: "[^A-Za-z0-9]+", with: " ", options: .regularExpression)
            return words.range(of: secretNames, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
    private static let secretNames = "password|passcode|passphrase|\\b(?:pin(?: ?code)?|cvv2?|cvc2?|otp|secret|token|ssn|social security"
        + "|(?:security|verification|authentication|login|recovery|backup|one time|2 ?fa|sms) codes?"
        + "|(?:api|private|secret|access|recovery|licen[cs]e) ?keys?|(?:credit |debit )?card ?(?:number|no)|cc ?(?:number|csc|exp)|expir(?:y|ation)|mm ?yy(?:yy)?|digit \\d|account ?(?:number|no)|iban|digit code|enter (?:the |your )?code"
        + "|(?:recovery|seed|secret) phrase)\\b"

    /// The overlay lies over the whole screen and clicks pass through it, so it is never what is in the way.
    /// By its program's name (SwiftTool's "overlay-DIGEST") and its level, the screen saver's.
    public static func isOverlay(owner: String?, layer: Int?) -> Bool {
        layer == 1000 && owner?.range(of: "^overlay-[0-9a-f]{16}$", options: .regularExpression) != nil
    }
}
