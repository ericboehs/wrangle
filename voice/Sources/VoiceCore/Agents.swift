import Foundation

/// Asking the user's named agent sessions by voice. Ruby reads the request and talks to the relay
/// (`wrangle agents parse|ask`); this side decides when to ask Ruby, holds the confirmation, and shows the answer,
/// which is untrusted text: it is only shown and spoken, never read as a command or passed to anything.
public enum Agents {
    /// Worth asking `wrangle agents parse` about: anything else goes straight to `wrangle do`. Ruby decides whether a
    /// live session is meant; this only has to let through everything Ruby reads (agent_ask.rb, agent_status.rb;
    /// test/fixtures/voice_agent_sentences.txt is checked on both sides).
    public static func might(_ request: String) -> Bool {
        let words = request.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/[.!?]+$/, with: "")
        let filler = /(?i)^(?:(?:hey|ok|okay|so|um|uh|please|wrangler)\b[,\s]*|(?:can|could|would)\s+you\s+)+/
        let bare = words.replacing(filler, with: "")
        if bare.firstMatch(of: /(?i)^(?:ask|tell)\s+\S+\s+\S/) != nil { return true }
        if bare.firstMatch(of: /(?i)^(?:ask|tell|list|show|which|what|are|any|my)\b.*\bagents\b/) != nil { return true }
        let status = [
            /(?i)what(?:'s|’s|\s+is)\s+.+?\s+(?:status|doing|working\s+on|up\s+to)/,
            /(?i)(?:what(?:'s|’s|\s+is)\s+)?(?:the\s+)?status\s+(?:of|on|for)\s+.+/,
            /(?i)how(?:'s|’s|\s+is)\s+.+?\s+(?:doing|going)/,
            /(?i)check\s+(?:on|in\s+(?:on|with))\s+.+/,
            /(?i)(?:get|give\s+me)\s+(?:a\s+)?status(?:\s+(?:update|report))?\s+(?:from|on|for)\s+.+/,
            /(?i)(?:go\s+to|open|switch\s+to)\s+.+?\s+and\s+ask\s+.+/,
            /(?i).+?\s+status(?:\s+(?:update|report))?/,
        ]
        return status.contains { words.wholeMatch(of: $0) != nil || bare.wholeMatch(of: $0) != nil }
    }

    /// Shown and spoken only: no control, format (bidi, zero width), private or unassigned characters. Line breaks stay.
    public static func visible(_ text: String) -> String {
        let escapes = /\u{1B}\[[0-?]*[ -\/]*[@-~]|\u{1B}\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)?|\u{1B}[@-_]/
        let unescaped = text.replacing(escapes, with: "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\t", with: "  ")
        var kept = String.UnicodeScalarView()
        for scalar in unescaped.unicodeScalars {
            if scalar == "\n" { kept.append(scalar); continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: continue
            default: kept.append(scalar)
            }
        }
        return String(kept).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The panel's lines for an agent's words: each marked, so none passes for the app's own.
    public static func quoted(_ text: String) -> String {
        visible(text).split(separator: "\n", omittingEmptySubsequences: false).map { "› \($0)" }.joined(separator: "\n")
    }

    /// Taken from the front of the app's arguments: `--agents RELAY PATH` and `--no-speak`.
    public struct Options: Equatable, Sendable {
        public var relay = "", path = ""
        public var enabled = false, speak = true

        public init() {}

        public mutating func take(_ args: [String]) throws -> [String] {
            var rest = args[...]
            while let flag = rest.first, ["--agents", "--no-speak"].contains(flag) {
                rest.removeFirst()
                if flag == "--no-speak" { speak = false; continue }
                guard rest.count >= 2 else { throw AgentsProblem("--agents needs a relay and a PATH") }
                relay = rest.removeFirst()
                path = rest.removeFirst()
                enabled = true
            }
            return Array(rest)
        }

        /// What `wrangle agents` runs with: the relay found when `wrangle voice` started, and the shell's PATH.
        public func environment(_ base: [String: String]) -> [String: String] {
            var env = base
            if !relay.isEmpty { env["WRANGLE_AGENT_LINK"] = relay }
            if !path.isEmpty { env["PATH"] = path }
            return env
        }
    }

    /// What `wrangle agents parse` made of a request.
    public enum Plan: Equatable, Sendable {
        case none
        case list(heading: String, text: String)
        case ask(Question)
        case say(heading: String, text: String)

        public init(_ line: String) {
            struct Wire: Decodable { let kind: String; let heading, text, name, words: String?; let pid: Int? }
            guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else { self = .none; return }
            switch wire.kind {
            case "list": self = .list(heading: visible(wire.heading ?? "Agents"), text: visible(wire.text ?? ""))
            case "say": self = .say(heading: visible(wire.heading ?? ""), text: visible(wire.text ?? ""))
            case "ask":
                guard let pid = wire.pid, let name = wire.name, let words = wire.words,
                      !visible(name).isEmpty, !words.isEmpty else { self = .none; return }
                self = .ask(Question(pid: pid, name: visible(name), words: words))
            default: self = .none
            }
        }

        /// The live session names, for the recognizer's vocabulary.
        public static func names(_ line: String) -> [String]? {
            struct Wire: Decodable { let names: [String]? }
            return (try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)))?.names?.map(visible)
        }
    }

    public struct Question: Equatable, Sendable {
        public let pid: Int
        public let name, words: String

        public init(pid: Int, name: String, words: String) {
            self.pid = pid; self.name = name; self.words = words
        }

        /// What `wrangle agents ask` gets: the pid addresses it, the name must still belong to that pid. Exactly the
        /// words shown: `problem` refuses any with characters the panel would not show.
        public var arguments: [String] {
            ["agents", "ask", "--json", "--pid", String(pid), "--name", name, "--", visible(words)]
        }

        /// The confirmation: who, and exactly the words that will be sent.
        public var prompt: (heading: String, detail: String) {
            ("Ask \(name): “\(visible(words))”", "Agents can run commands. Check the words before you send them.")
        }

        public static let longestName = 40

        /// Why this cannot be confirmed, or nil: the panel must show every word that is sent, uncut, and nothing else.
        public var problem: String? {
            if name.count > Question.longestName { return "That agent's name is too long to confirm." }
            if visible(words) != words.trimmingCharacters(in: .whitespacesAndNewlines) {
                return "Those words have characters that cannot be shown. Nothing was sent."
            }
            let heading = prompt.heading
            if brief(heading, lines: 3, characters: 300) != heading { return "Too long to confirm. Try a shorter question." }
            return nil
        }
    }

    /// What `wrangle agents ask` printed: the panel's heading and lines, and what to read aloud.
    public struct Answer: Equatable, Sendable {
        public let heading, detail, spoken: String
        public let replied: Bool

        public init(_ output: String, status: Int32, name: String) {
            struct Wire: Decodable { let kind: String; let heading, text, speak: String? }
            let line = output.split(separator: "\n").last.map(String.init) ?? ""
            guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(line.utf8)) else {
                heading = "Could not ask \(name)"
                detail = brief(visible(output.isEmpty ? "Exit \(status)" : output), lines: 4, characters: 300)
                spoken = ""; replied = false
                return
            }
            replied = wire.kind == "reply"
            heading = visible(wire.heading ?? name)
            let text = wire.text ?? ""
            detail = replied ? Agents.quoted(text) : visible(text)
            spoken = replied ? visible(wire.speak ?? "").replacingOccurrences(of: "\n", with: " ") : ""
        }
    }

    /// The tap that sends a question, as `Session` takes one: only a release within `Session.tap` of the key going
    /// down sends. Holding on means the user is speaking again: the question is dropped and the app listens. A tap
    /// begun within `arming` of it appearing never sends: the user may still have been tapping to finish speaking.
    /// Unanswered for `wait`, it lapses.
    public struct Confirm: Equatable, Sendable {
        public static let arming = Duration.milliseconds(600)
        public static let wait = Duration.seconds(15)
        public enum Press: Equatable, Sendable { case none, early, down }
        public enum Release: Equatable, Sendable { case none, send(Question), dropped }

        public private(set) var pending: Question?
        private var shown = ContinuousClock.now
        private var down: ContinuousClock.Instant?
        /// A press before arming: never a tap, but holding it on still drops the question and listens.
        private var early: ContinuousClock.Instant?

        public init() {}

        public mutating func offer(_ question: Question, now: ContinuousClock.Instant = .now) {
            pending = question
            shown = now
            down = nil
            early = nil
        }

        /// The question's time is up and no key is on it: it is dropped. True when it was.
        @discardableResult
        public mutating func expire(now: ContinuousClock.Instant = .now) -> Bool {
            guard pending != nil, down == nil, early == nil, now - shown >= Confirm.wait else { return false }
            return cancel()
        }

        /// The key went down. Nothing is sent until it comes up.
        public mutating func press(now: ContinuousClock.Instant = .now) -> Press {
            guard pending != nil else { return .none }
            guard now - shown < Confirm.wait else { cancel(); return .none }
            guard now - shown >= Confirm.arming else { early = now; return .early }
            down = now
            return .down
        }

        /// The key came up: a short tap sends, anything longer drops the question.
        public mutating func release(now: ContinuousClock.Instant = .now) -> Release {
            early = nil
            guard let since = down else { return .none }
            down = nil
            guard let question = pending, now - since < Session.tap, since - shown < Confirm.wait else {
                cancel()
                return .dropped
            }
            pending = nil
            return .send(question)
        }

        /// Still held after a tap's time: the question is dropped, and the user is speaking again.
        public mutating func hold(now: ContinuousClock.Instant = .now) -> Bool {
            guard let since = down ?? early, pending != nil, now - since >= Session.tap else { return false }
            cancel()
            return true
        }

        /// True when there was one to drop.
        @discardableResult
        public mutating func cancel() -> Bool {
            defer { pending = nil; down = nil; early = nil }
            return pending != nil
        }
    }

    /// Nothing else is going on: no question, offer, recording, running command or agent run, and no voice. Only
    /// then is an agent's answer shown or spoken, so it can never cover something a tap would answer.
    public static func quiet(_ session: Session, running: Bool, asking: Bool, speaking: Bool) -> Bool {
        session == .idle && !running && !asking && !speaking
    }

    /// The speech model's news may take the panel only when nothing on it waits for a tap.
    public static func mayAnnounce(_ session: Session, asking: Bool) -> Bool {
        session == .idle && !asking
    }

    /// Answers waiting for the app to be quiet, in the order they came. None is dropped: each waits its turn.
    public struct Inbox<Item: Sendable>: Sendable {
        public private(set) var items = [Item]()

        public init() {}

        public var isEmpty: Bool { items.isEmpty }

        public mutating func add(_ item: Item) { items.append(item) }

        /// The next answer, only when it is quiet; otherwise it stays queued.
        public mutating func next(quiet: Bool) -> Item? {
            guard quiet, !items.isEmpty else { return nil }
            return items.removeFirst()
        }
    }
}

public struct AgentsProblem: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}
