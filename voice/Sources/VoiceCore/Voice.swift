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
                let words = #"(?i)\b(delete|send|buy|pay|purchase|remove|erase|empty|submit|post|sign\s+out|log\s+out|shut\s+down|restart)\b"#
                return says?.range(of: words, options: .regularExpression) != nil
            case "key":
                let parts = key?.lowercased().split(separator: "+") ?? []
                return parts.contains("super") && ["q", "delete", "backspace"].contains(parts.last ?? "")
            default: return false
            }
        }
    }

    public let request, batch, flag, summary: String
    public let risky: Bool

    // What the panel says afterwards: the steps in words, unless the tool had something to add.
    public func report(_ output: String) -> String {
        let lines = output.split(separator: "\n")
        return lines.allSatisfy { $0.hasSuffix(" ok") } ? "✓ \(summary)" : output
    }

    public init(request: String, batch: String) throws {
        let steps = try JSONDecoder().decode([Step].self, from: Data(batch.utf8))
        guard let first = steps.first else { throw CocoaError(.fileReadCorruptFile) }
        self.request = request
        self.batch = batch
        flag = first.action == "open" ? "--here" : "--front"
        summary = steps.map(\.words).joined(separator: "\n")
        risky = steps.contains(where: \.risky)
    }
}

public enum Session: Equatable {
    case idle, listening, running, confirming(Plan, until: ContinuousClock.Instant)
    case asking(String, until: ContinuousClock.Instant), agent(String)

    public mutating func fallback(_ request: String, status: Int32, enabled: Bool, dry: Bool,
                                  now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        guard self == .running, status == 2, enabled, !dry else { return nil }
        let deadline = now + .seconds(8)
        self = .asking(request, until: deadline)
        return deadline
    }

    public mutating func press(now: ContinuousClock.Instant = .now) -> Plan? {
        switch self {
        case .idle: self = .listening
        case let .asking(request, deadline): self = now < deadline ? .agent(request) : .idle
        case .agent: self = .idle
        case let .confirming(plan, deadline):
            guard now < deadline else { self = .idle; return nil }
            self = .running
            return plan
        default: break
        }
        return nil
    }

    public mutating func release() -> Bool {
        guard self == .listening else { return false }
        self = .running
        return true
    }

    public mutating func preview(_ plan: Plan, now: ContinuousClock.Instant = .now) {
        if self == .running && plan.risky { self = .confirming(plan, until: now + .seconds(8)) }
    }

    public mutating func cancel() { self = .idle }
}
