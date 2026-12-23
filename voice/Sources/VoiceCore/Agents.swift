import Foundation

/// Asking the user's named agent sessions by voice. Ruby reads the request and talks to the relay
/// (`wrangle agents parse|ask`); this side decides when to ask Ruby, holds the confirmation, and shows the answer,
/// which is untrusted text: it is only shown and spoken, never read as a command or passed to anything.
public enum Agents {
    /// Worth asking `wrangle agents parse` about: anything else goes straight to `wrangle do`.
    public static func might(_ request: String) -> Bool {
        request.firstMatch(of: /(?i)^\s*(?:ask|tell|list|show|which|what|are|any|my)\b/) != nil
            && (request.firstMatch(of: /(?i)^\s*(?:ask|tell)\s+\S+\s+\S/) != nil
                || request.firstMatch(of: /(?i)\bagents\b/) != nil)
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

        /// What `wrangle agents ask` gets: the pid addresses it, the name must still belong to that pid.
        public var arguments: [String] { ["agents", "ask", "--json", "--pid", String(pid), "--name", name, "--", words] }

        /// The confirmation: who, and exactly the words that will be sent.
        public var prompt: (heading: String, detail: String) {
            ("Ask \(name): “\(visible(words))”", "Agents can run commands. Check the words before you send them.")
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

    /// The tap that sends a question. A tap begun within `arming` of it appearing never sends: the user may still
    /// have been tapping to finish speaking. Unanswered for `wait`, it lapses.
    public struct Confirm: Equatable, Sendable {
        public static let arming = Duration.milliseconds(600)
        public static let wait = Duration.seconds(15)
        public enum Press: Equatable, Sendable { case none, early, send(Question) }

        public private(set) var pending: Question?
        private var shown = ContinuousClock.now

        public init() {}

        public mutating func offer(_ question: Question, now: ContinuousClock.Instant = .now) {
            pending = question
            shown = now
        }

        public mutating func press(now: ContinuousClock.Instant = .now) -> Press {
            guard let question = pending else { return .none }
            guard now - shown < Confirm.wait else { pending = nil; return .none }
            guard now - shown >= Confirm.arming else { return .early }
            pending = nil
            return .send(question)
        }

        /// True when there was one to drop.
        @discardableResult
        public mutating func cancel() -> Bool {
            defer { pending = nil }
            return pending != nil
        }
    }
}

public struct AgentsProblem: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}
