import Foundation

public func clean(_ transcript: String) -> String {
    var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    if let last = text.last, ".!?".contains(last) { text.removeLast() }
    // Match quotes before separators, just as Instant does. Rewrite only whole click clauses.
    func clause(_ part: Substring) -> String {
        String(part).replacingOccurrences(
            of: #"(?i)^(\s*)click\s+(?:on\s+)?the\s+(.+?)\s+(?:button|link|menu)(\s*)$"#,
            with: "$1click $2$3", options: .regularExpression)
    }
    var start = text.startIndex
    var result = ""
    for token in text.matches(of: /(?i)"[^"]*"|“[^”]*”|,|\b(?:then|and)\b/) {
        if token.output.hasPrefix("\"") || token.output.hasPrefix("“") { continue }
        result += clause(text[start..<token.range.lowerBound]) + token.output
        start = token.range.upperBound
    }
    return (result + clause(text[start...])).trimmingCharacters(in: .whitespacesAndNewlines)
}

// A panel holds a few lines: a long error must not cover the screen.
public func brief(_ message: String, lines: Int = 8, characters: Int = 500) -> String {
    let kept = message.split(separator: "\n", omittingEmptySubsequences: false).prefix(lines).joined(separator: "\n")
    let short = String(kept.prefix(characters))
    return short.count < message.count ? short + " …" : short
}

// The model's words never pass for this app's own: a line that reads "Tap … to send" stays marked as the agent's.
public func fromAgent(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false).map { "Agent › \($0)" }.joined(separator: "\n")
}

// What the panel asks before a risky plan or the agent runs. It names the app, settled during the preview.
/// The shortcut as a Mac writes it: ctrl+option+space is ⌃⌥Space.
public func keys(_ chord: String) -> String {
    let symbols = ["ctrl": "⌃", "control": "⌃", "option": "⌥", "alt": "⌥", "shift": "⇧", "cmd": "⌘", "command": "⌘"]
    return chord.lowercased().split(separator: "+").map { symbols[String($0)] ?? $0.capitalized }.joined()
}

/// Under a question: how to answer it.
public func answers(_ chord: String) -> String {
    "Tap \(keys(chord)) to do it  ·  hold to speak again  ·  esc to cancel"
}

// What the agent said, without the steps it reported on the way.
public func answer(_ lines: [String]) -> String {
    lines.drop(while: { $0 == "Looking…" || $0.hasPrefix("Act: ") }).joined(separator: "\n")
}

public struct Plan: Equatable, Sendable {
    struct Step: Decodable {
        let action: String
        let says, key, text, app, url, to, button: String?
        let count: Int?

        // The step in words: what the panel shows before it happens.
        var words: String {
            switch action {
            case "click":
                let verb = button == "right" ? "Right-click" : count == 2 ? "Double-click" : "Click"
                return "\(verb) “\(says ?? "")”"
            case "key": return "Press \(spelled(key ?? ""))"
            case "hide": return "Hide \(app ?? "")"
            case "type": return "Type “\((text ?? "").replacingOccurrences(of: "\n", with: "⏎"))”"
            case "wheel": return to == "top" || to == "bottom" ? "Scroll to the \(to ?? "")" : "Scroll \(to ?? "")"
            case "open": return "Open \(app ?? url ?? "")"
            default: return action
            }
        }

        private func spelled(_ combo: String) -> String {
            let names = ["super": "Command", "ctrl": "Control", "alt": "Option", "shift": "Shift",
                         "space": "Space", "BackSpace": "Delete", "Delete": "Forward Delete",
                         "Page_Down": "Page Down", "Page_Up": "Page Up", "bracketleft": "[",
                         "bracketright": "]", "plus": "+", "minus": "-"]
            return combo.split(separator: "+").map { part in
                names[String(part)] ?? (part.count == 1 ? part.uppercased() : String(part))
            }.joined(separator: "-")
        }

        var risky: Bool {
            switch action {
            case "click":
                let words = #"(?i)\b(delete|send|buy|pay|purchase|remove|erase|empty|submit|post|sign\s+out|log\s*out|shut\s+down|restart|check\s*out|clear|archive|discard|reset|trash)\b"#
                return says?.range(of: words, options: .regularExpression) != nil
            case "key":
                let parts = key?.lowercased().split(separator: "+") ?? []
                return parts.contains("super") && ["q", "delete", "backspace"].contains(parts.last ?? "")
            default: return false
            }
        }
    }

    public let request, batch, app, summary: String
    public let risky: Bool

    /// For `wrangle do`: only in the app that was in front for the preview, which must still be in front.
    public var arguments: [String] { [request, "--app", app, "--require-front"] }

    // What the panel says afterwards: the steps in words, unless the tool had something to add.
    public func report(_ output: String) -> String {
        let lines = output.split(separator: "\n")
        return lines.allSatisfy { $0.hasSuffix(" ok") } ? "✓ \(summary)" : output
    }

    public init(request: String, batch: String, app: String) throws {
        let steps = try JSONDecoder().decode([Step].self, from: Data(batch.utf8))
        guard !steps.isEmpty, !app.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        self.request = request
        self.batch = batch
        self.app = app
        summary = steps.map(\.words).joined(separator: "\n")
        risky = steps.contains(where: \.risky)
    }
}
public enum Session: Equatable {
    case idle, listening, running, confirming(Plan, until: ContinuousClock.Instant)
    case asking(String, app: String, until: ContinuousClock.Instant), agent(String, app: String)
    /// The key went down on a question. A short tap answers it; holding on drops it and starts listening.
    indirect case tapping(Session, since: ContinuousClock.Instant)

    public static let tap = Duration.milliseconds(400)

    public enum Press: Equatable { case listen, submit, wait, stop, none }
    public enum Release: Equatable { case none, confirmed(Plan), ask(String, app: String), dropped }
    /// A forgotten microphone is closed, and what it heard dropped, after this long.
    public static let longest = Duration.seconds(60)

    public mutating func fallback(_ request: String, app: String, status: Int32, enabled: Bool, dry: Bool,
                                  now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        guard self == .running, status == 2, enabled, !dry else { return nil }
        let deadline = now + .seconds(8)
        self = .asking(request, app: app, until: deadline)
        return deadline
    }

    public mutating func press(now: ContinuousClock.Instant = .now) -> Press {
        switch self {
        // A tap starts listening, and the next one sends what was heard.
        case .idle: self = .listening; return .listen
        case .listening: self = .running; return .submit
        case .asking(_, _, let deadline), .confirming(_, let deadline):
            guard now < deadline else { self = .idle; return .stop }
            self = .tapping(self, since: now)
            return .wait
        // A tap stops the agent or a running command.
        case .agent, .running: self = .idle; return .stop
        default: return .none
        }
    }

    /// Still held after a tap's time: the user meant to speak again, so the pending question is dropped.
    public mutating func hold(now: ContinuousClock.Instant = .now) -> Bool {
        guard case let .tapping(_, since) = self, now - since >= Session.tap else { return false }
        self = .listening
        return true
    }

    public mutating func release(now: ContinuousClock.Instant = .now) -> Release {
        switch self {
        case let .tapping(.confirming(plan, deadline), since) where now - since < Session.tap && now < deadline:
            self = .running
            return .confirmed(plan)
        case let .tapping(.asking(request, app, deadline), since) where now - since < Session.tap && now < deadline:
            self = .agent(request, app: app)
            return .ask(request, app: app)
        case .tapping: self = .idle; return .dropped
        default: return .none
        }
    }

    public mutating func preview(_ plan: Plan, now: ContinuousClock.Instant = .now) {
        if self == .running && plan.risky { self = .confirming(plan, until: now + .seconds(8)) }
    }

    public mutating func cancel() { self = .idle }
}
