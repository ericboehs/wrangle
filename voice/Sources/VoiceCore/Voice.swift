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
/// Under the agent at work, a correction being spoken, and a question from the agent.
public func agentHint(_ chord: String) -> String { "Tap \(keys(chord)) to correct it  ·  esc to stop" }
public func correctionHint(_ chord: String) -> String {
    "Tap \(keys(chord)) to send the correction  ·  esc to drop it  ·  say “stop” to stop"
}
public func questionHint(_ chord: String) -> String {
    "Tap \(keys(chord)) to allow just this  ·  hold to correct instead  ·  esc for no"
}

/// A correction that is only “stop” or “cancel” stops the agent instead.
public func isStop(_ said: String) -> Bool {
    ["stop", "cancel"].contains(clean(said).lowercased().trimmingCharacters(in: .punctuationCharacters))
}

/// One line from `wrangle agent --protocol`. Only `ask` ever becomes a question, and its words are the guard's;
/// the model's words arrive only inside `step` and `done`, which the panel marks as the agent's.
public enum AgentMessage: Equatable, Sendable {
    case step(String), ask(id: Int, question: String, detail: String), done(String), failed(String), other(String)
    /// Marks to show the user, drawn by the app below its panel; never a question, never text of the panel's.
    /// `avoid`: the lines of text on the screen, which no label covers.
    case draw([Mark], avoid: [CGRect] = [])

    public init(_ line: String) {
        struct Wire: Decodable { let type: String; let text, question, detail: String?; let id: Int? }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else { self = .other(line); return }
        switch wire.type {
        case "step": self = .step(wire.text ?? "")
        case "ask":
            guard let id = wire.id, let question = wire.question else { self = .other(line); return }
            self = .ask(id: id, question: question, detail: wire.detail ?? "")
        case "done": self = .done(wire.text ?? "")
        case "failed": self = .failed(wire.text ?? "")
        case "draw":
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let boxes = (object?["avoid"] as? [Any] ?? []).prefix(400).compactMap { box -> CGRect? in
                let list = box as? [Any] ?? []
                let numbers = list.compactMap { $0 as? NSNumber }.map(\.doubleValue)
                guard numbers.count == list.count else { return nil }
                guard numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return nil }
                return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            }
            self = .draw(Drawing.marks(object?["marks"] as? [[String: Any]] ?? []), avoid: boxes)
        default: self = .other(line)
        }
    }
}

/// What the app writes to `wrangle agent --protocol`, one JSON object a line.
public enum AgentReply: Equatable, Sendable {
    case answer(Int, yes: Bool), say(String), hold, resume, stop

    public var line: String {
        let object: [String: Any] = switch self {
        case let .answer(id, yes): ["type": "answer", "id": id, "yes": yes]
        case let .say(text): ["type": "say", "text": text]
        case .hold: ["type": "hold"]
        case .resume: ["type": "resume"]
        case .stop: ["type": "stop"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

public enum Session: Equatable {
    case idle, listening, running, confirming(Plan, until: ContinuousClock.Instant)
    case asking(String, app: String, until: ContinuousClock.Instant), agent(String, app: String)
    /// Listening for a correction while the agent works. The agent holds: no further step runs meanwhile.
    case correcting(String, app: String)
    /// The correction is being written out. No question is shown meanwhile: it would hide the correction.
    case sending(String, app: String)
    /// The agent asks before one step. A tap that begins within `arming` of it appearing never approves.
    case question(Int, request: String, app: String, shown: ContinuousClock.Instant, until: ContinuousClock.Instant)
    /// The key went down on a question. A short tap answers it; holding on drops it and starts listening.
    indirect case tapping(Session, since: ContinuousClock.Instant)

    public static let tap = Duration.milliseconds(400)
    public static let arming = Duration.milliseconds(1200)
    public static let answerWait = Duration.seconds(30)

    public enum Press: Equatable { case listen, submit, wait, stop, none, correct, say }
    public enum Release: Equatable { case none, confirmed(Plan), ask(String, app: String), dropped, answer(Int, yes: Bool) }
    public enum Escape: Equatable { case stop, resume, answer(Int, yes: Bool) }
    /// A forgotten microphone is closed, and what it heard dropped, after this long.
    public static let longest = Duration.seconds(60)

    /// The microphone is open: for a request, or for a correction.
    public var hearing: Bool {
        if case .correcting = self { return true }
        return self == .listening
    }

    public mutating func fallback(_ request: String, app: String, status: Int32, enabled: Bool, dry: Bool,
                                  now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        guard self == .running, status == 2, enabled, !dry else { return nil }
        let deadline = now + .seconds(8)
        self = .asking(request, app: app, until: deadline)
        return deadline
    }

    /// With `--agent-direct` the offer is taken at once. One word is more likely a mishearing than a request, so
    /// it is still offered. True when the agent is now at work.
    public mutating func delegate() -> Bool {
        guard case let .asking(request, app, _) = self,
              request.split(whereSeparator: \.isWhitespace).count > 1 else { return false }
        self = .agent(request, app: app)
        return true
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
        case .question: self = .tapping(self, since: now); return .wait
        // While the agent works a tap listens for a correction, and the next sends it.
        case let .agent(request, app): self = .correcting(request, app: app); return .correct
        case let .correcting(request, app): self = .sending(request, app: app); return .say
        case .running: self = .idle; return .stop
        default: return .none
        }
    }

    /// Still held after a tap's time: the user meant to speak again, so the pending question is dropped. On the
    /// agent's question that is a correction, which says no to the step.
    public mutating func hold(now: ContinuousClock.Instant = .now) -> Bool {
        guard case let .tapping(pending, since) = self, now - since >= Session.tap else { return false }
        if case let .question(_, request, app, _, _) = pending {
            self = .correcting(request, app: app)
        } else {
            self = .listening
        }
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
        case let .tapping(.question(id, request, app, shown, until), since):
            guard now < until else { self = .agent(request, app: app); return .answer(id, yes: false) }
            // Begun too soon after the question appeared: the user may have been reaching to talk.
            guard since - shown >= Session.arming, now - since < Session.tap else {
                self = .question(id, request: request, app: app, shown: shown, until: until)
                return .none
            }
            self = .agent(request, app: app)
            return .answer(id, yes: true)
        case .tapping: self = .idle; return .dropped
        default: return .none
        }
    }

    /// Esc: while correcting it only drops the correction, on a question it says no, otherwise it stops.
    public mutating func escape() -> Escape {
        switch self {
        case let .correcting(request, app): self = .agent(request, app: app); return .resume
        case let .question(id, request, app, _, _), let .tapping(.question(id, request, app, _, _), _):
            self = .agent(request, app: app)
            return .answer(id, yes: false)
        default: self = .idle; return .stop
        }
    }

    /// The correction is sent (or dropped): the agent is at work again. False when the session moved on.
    @discardableResult
    public mutating func sent() -> Bool {
        guard case let .sending(request, app) = self else { return false }
        self = .agent(request, app: app)
        return true
    }

    /// The agent asks. Only while it is plainly at work; otherwise the answer is no at once.
    public mutating func ask(_ id: Int, now: ContinuousClock.Instant = .now) -> Bool {
        guard case let .agent(request, app) = self else { return false }
        self = .question(id, request: request, app: app, shown: now, until: now + Session.answerWait)
        return true
    }

    /// Unanswered in time: no. True when that question was still up.
    public mutating func expire(_ id: Int) -> Bool {
        switch self {
        case let .question(asked, request, app, _, _), let .tapping(.question(asked, request, app, _, _), _):
            guard asked == id else { return false }
            self = .agent(request, app: app)
            return true
        default: return false
        }
    }

    public mutating func preview(_ plan: Plan, now: ContinuousClock.Instant = .now) {
        if self == .running && plan.risky { self = .confirming(plan, until: now + .seconds(8)) }
    }

    public mutating func cancel() { self = .idle }
}

/// The app's long-running jobs, kept apart: the agent's run is never replaced by a correction's job, so a stop
/// always reaches both.
@MainActor
public final class Jobs {
    public var work: Task<Void, Never>?
    public var agent: Task<Void, Never>?

    public init() {}

    public func cancel() {
        work?.cancel()
        agent?.cancel()
    }
}

/// What a finished agent run shows. Only stdout carries protocol lines; stderr is shown as plain text when the
/// run ended without a message of its own, and is never parsed.
public func agentOutcome(ended: (text: String, status: Int32)?, stderr: String, steps: [String]) -> (String, Int32?) {
    if let ended { return (ended.text, ended.status) }
    let said = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    return (said.isEmpty ? steps.joined(separator: "\n") : said, nil)
}
